# frozen_string_literal: true

require 'tmpdir'
require_relative '../lib/services/family_commands'
require_relative '../lib/services/family_store'

RSpec.describe FamilyCommands do
  let(:chat_id) { -10012345 }
  let(:telegram_bot) do
    instance_double(TelegramBot, admin_chat_id: '99', username: 'FamilyBot', send_message: true, publish_message: 500,
                                 edit_message: true, pin_message: true, unpin_message: true, delete_message: true,
                                 answer_callback: true)
  end
  let(:sent_at) { Time.local(2026, 11, 27, 15) }
  let(:commands) { described_class.new(@store, telegram_bot, chat_id) }

  around do |example|
    Dir.mktmpdir do |directory|
      @store = FamilyStore.new(File.join(directory, 'family.sqlite3'))
      example.run
    ensure
      @store&.close
    end
  end

  def message(text, id: 42, target: chat_id, author_id: 10, type: 'supergroup')
    {
      'message_id' => id, 'date' => sent_at.to_i, 'text' => text,
      'chat' => { 'id' => target, 'type' => type }, 'from' => { 'id' => author_id }
    }
  end

  def callback(data, target: chat_id, author_id: 10, type: 'supergroup', message_id: 500)
    { 'id' => 'click', 'data' => data, 'message' => message('', id: message_id, target: target, type: type),
      'from' => { 'id' => author_id } }
  end

  def private_message(text, id: 42)
    message(text, id: id, target: 99, author_id: 99, type: 'private')
  end

  it 'stores a group member’s note once and ignores other chats and bot mentions' do
    commands.process(message('/note Чужой чат', target: -10099999))
    commands.process(message('/note@OtherBot Чужая команда'))
    note = message('/note@familybot Ключи <на полке>')
    2.times { commands.process(note) }
    commands.process(message('/notes', author_id: 20))

    expect(@store.records.size).to eq(1)
    expect(telegram_bot).to have_received(:send_message).with('#42 · Ключи <на полке>', chat_id: chat_id, parse_mode: nil)
    commands.process(message('/delnote 42', author_id: 20))
    expect(@store.notes(chat_id)).to be_empty
  end

  it 'retries an overdue reminder after a failed send and stores successful delivery' do
    commands.process(message('/remind завтра 19:00 Позвонить'))
    commands.process(message('/remind 31.11.2026 19:00 Неверная дата', id: 43))
    due_at = Time.local(2026, 11, 28, 19)
    expect(@store.reminders(chat_id).map { |record| record['due_at'] }).to eq([due_at.to_i])

    notification = '🔔 Напоминание: Позвонить'
    allow(telegram_bot).to receive(:send_message).with(notification, chat_id: chat_id, parse_mode: nil)
                                                 .and_return(false, true)
    commands.deliver_due(due_at - 60)
    commands.deliver_due(due_at + 60)
    expect(@store.reminders(chat_id).size).to eq(1)
    commands.deliver_due(due_at + 120)
    commands.deliver_due(due_at + 180)

    expect(telegram_bot).to have_received(:send_message).with(notification, chat_id: chat_id, parse_mode: nil).twice
    expect(@store.reminders(chat_id)).to be_empty
    expect(@store.records.first['sent_at']).to be_a(Integer)
  end

  it 'sends the group ID to the owner privately for setup' do
    commands.process(message('/chatid@FamilyBot'))
    commands.process(message('/chatid@FamilyBot', author_id: 99))

    expect(telegram_bot).to have_received(:send_message).with("ID группы: #{chat_id}", parse_mode: nil).once
  end

  it 'opens family notes privately for the owner and pins the same group message on repeat' do
    commands.process(message('/note Список покупок'))
    commands.process(message('/open 42', target: 77, author_id: 77, type: 'private'))
    commands.process(message('/pin 42', author_id: 99))
    commands.handle_callback(callback("pin:#{chat_id}:42", author_id: 99))
    expect(telegram_bot).to have_received(:publish_message).once
    expect(telegram_bot).not_to have_received(:pin_message)

    pin_button = { text: '📌 Закрепить в группе', callback_data: "pin:#{chat_id}:42" }
    mode_button = { text: 'С чекбоксами', callback_data: "mode:#{chat_id}:42:1" }
    commands.process(message('/open 42', target: 99, author_id: 99, type: 'private'))
    expect(telegram_bot).to have_received(:publish_message)
      .with(99, '#42 · Список покупок', [a_collection_including(mode_button), a_collection_including(pin_button)])
    commands.handle_callback(callback(pin_button[:callback_data], target: 99, author_id: 99, type: 'private'))
    commands.process(message('/pin 42', target: 99, author_id: 99, type: 'private'))

    expect(telegram_bot).to have_received(:publish_message).with(chat_id, '#42 · Список покупок', []).once
    expect(telegram_bot).to have_received(:pin_message).with(chat_id, 500).twice
    expect(@store.note(chat_id, 42)['group_message_id']).to eq(500)
  end

  it 'saves a note from the owner’s private chat without posting it to the group' do
    commands.process(message('/note Заметка из группы'))
    commands.process(message('/note Чужая заметка', target: 77, author_id: 77, type: 'private'))
    private_note = message('/note Заметка из лички', target: 99, author_id: 99, type: 'private')
    2.times { commands.process(private_note) }
    commands.process(message('/notes'))

    expect(@store.notes(chat_id).map { |note| note.values_at('id', 'body') })
      .to eq([[43, 'Заметка из лички'], [42, 'Заметка из группы']])
    expect(telegram_bot).to have_received(:publish_message).with(chat_id, '#42 · Заметка из группы', any_args).once
    expect(telegram_bot).not_to have_received(:publish_message).with(chat_id, '#43 · Заметка из лички', any_args)
    expect(telegram_bot).to have_received(:publish_message).with(99, '#43 · Заметка из лички', any_args).at_least(:once)
    expect(telegram_bot).to have_received(:send_message)
      .with("#43 · Заметка из лички\n#42 · Заметка из группы", chat_id: chat_id, parse_mode: nil)
  end

  it 'asks for missing private note text in the private chat' do
    commands.process(message('/note', target: 99, author_id: 99, type: 'private'))

    expect(telegram_bot).to have_received(:send_message)
      .with(a_string_including('Новая семейная заметка', '500'), chat_id: 99, buttons: [[a_hash_including(text: 'Отмена')]])
    expect(@store.notes(chat_id)).to be_empty
  end

  it 'updates a pinned checklist from a private preview and handles duplicate callbacks' do
    commands.process(message("/note Список покупок\n- [ ] Молоко\n- [ ] Хлеб"))
    commands.process(message('/pin 42', target: 99, author_id: 99, type: 'private'))
    expect(telegram_bot).to have_received(:publish_message).once
    check_milk = "toggle:#{chat_id}:42:1:1"
    commands.handle_callback(callback(check_milk, target: -1008888))
    expect(@store.note(chat_id, 42)['checked_lines']).to be_nil

    2.times do
      commands.handle_callback(callback(check_milk, target: 99, author_id: 99, type: 'private', message_id: 501))
    end
    expect(@store.note(chat_id, 42)['checked_lines']).to eq('1')
    expect(telegram_bot).to have_received(:edit_message)
      .with(chat_id, 500, "#42 · Список покупок\n✅ Молоко\n⬜ Хлеб", any_args).once

    commands.handle_callback(callback("toggle:#{chat_id}:42:1:0"))
    expect(@store.note(chat_id, 42)['checked_lines']).to eq('')
    commands.process(message('/delnote 42'))
    expect(telegram_bot).to have_received(:delete_message).with(chat_id, 500)
  end

  it 'retries an update to a pinned note after a temporary Telegram failure' do
    commands.process(message("/note Покупки\n- [ ] Молоко"))
    commands.process(message('/pin 42', target: 99, author_id: 99, type: 'private'))
    allow(telegram_bot).to receive(:edit_message).and_return(nil, true)

    commands.handle_callback(callback("toggle:#{chat_id}:42:1:1"))
    expect(@store.notes_to_sync(chat_id).map { |note| note['id'] }).to eq([42])
    commands.sync_notes

    expect(@store.notes_to_sync(chat_id)).to be_empty
    expect(telegram_bot).to have_received(:edit_message).with(chat_id, 500, "#42 · Покупки\n✅ Молоко", any_args).twice
  end

  it 'does not offer the checkbox mode button in the group' do
    commands.process(message("/note Покупки\n- [ ] Молоко"))
    item = { text: '⬜ Молоко', callback_data: "toggle:#{chat_id}:42:1:1" }
    expect(telegram_bot).to have_received(:publish_message).with(chat_id, "#42 · Покупки\n⬜ Молоко", [[item]])
  end

  it 'switches a plain note between text and checkboxes only from the private chat' do
    body = "Покупки\nМолоко\n- Хлеб"
    commands.process(message("/note #{body}"))
    enable = "mode:#{chat_id}:42:1"
    disable = "mode:#{chat_id}:42:0"
    expect(telegram_bot).to have_received(:publish_message).with(chat_id, "#42 · #{body}", [])

    commands.handle_callback(callback(enable))
    expect(@store.note(chat_id, 42)['checkboxes']).to be_nil
    expect(telegram_bot).to have_received(:answer_callback).with('click', 'Кнопка недоступна.')

    private_callback = lambda do |data|
      callback(data, target: 99, author_id: 99, type: 'private', message_id: 501)
    end
    commands.handle_callback(private_callback.call(enable))
    commands.handle_callback(callback("toggle:#{chat_id}:42:1:1"))
    commands.handle_callback(callback(disable))
    expect(@store.note(chat_id, 42)['checkboxes']).to eq(1)
    commands.handle_callback(private_callback.call(disable))
    commands.handle_callback(callback("toggle:#{chat_id}:42:1:0"))
    expect(@store.note(chat_id, 42).values_at('body', 'checkboxes', 'checked_lines')).to eq([body, 0, '1'])
    expect(telegram_bot).to have_received(:edit_message).with(chat_id, 500, "#42 · #{body}", [])
    expect(telegram_bot).to have_received(:edit_message)
      .with(99, 501, "#42 · #{body}", [
              [{ text: '✏️ Изменить', callback_data: "edit:#{chat_id}:42" }, { text: 'С чекбоксами', callback_data: enable }],
              [{ text: '📌 Закрепить в группе', callback_data: "pin:#{chat_id}:42" },
               { text: 'Все заметки', callback_data: "notes:#{chat_id}:0" }]
            ])

    commands.handle_callback(private_callback.call(enable))
    expect(@store.note(chat_id, 42).values_at('checkboxes', 'checked_lines')).to eq([1, '1'])
    expect(telegram_bot).to have_received(:edit_message)
      .with(chat_id, 500, "#42 · Покупки\n✅ Молоко\n⬜ Хлеб", any_args).twice
  end

  it 'edits, unpins, and deletes a published note from the private chat' do
    commands.process(private_message("/note Покупки\n- [x] Молоко\n- [ ] Хлеб"))
    commands.process(private_message('/pin 1'))
    commands.process(private_message("/editnote 1 Покупки\nХлеб\nМолоко"))

    expect(@store.note(chat_id, 1).values_at('checked_lines', 'revision')).to eq(['2', 1])
    expect(telegram_bot).to have_received(:edit_message)
      .with(chat_id, 500, "#1 · Покупки\n⬜ Хлеб\n✅ Молоко", any_args)
    commands.handle_callback(callback("toggle:#{chat_id}:1:1:1"))
    expect(@store.note(chat_id, 1)['checked_lines']).to eq('2')

    commands.process(private_message('/unpin 1'))
    expect(telegram_bot).to have_received(:unpin_message).with(chat_id, 500)
    expect(@store.note(chat_id, 1)['group_message_id']).to eq(500)

    commands.process(private_message('/delnote 1'))
    expect(@store.note(chat_id, 1)).to be_nil
    expect(telegram_bot).to have_received(:delete_message).with(chat_id, 500)
  end

  it 'preserves an unchecked item on edit even if the copied source text still has an x' do
    commands.process(private_message("/note Покупки\n- [x] Молоко"))
    commands.handle_callback(callback("toggle:#{chat_id}:1:1:0", target: 99, author_id: 99, type: 'private'))
    commands.process(private_message("/editnote 1 К чаю\n- [x] Хлеб\n- [x] Молоко"))

    expect(@store.note(chat_id, 1)['checked_lines']).to eq('1')
    expect(telegram_bot).to have_received(:publish_message)
      .with(99, "#1 · К чаю\n✅ Хлеб\n⬜ Молоко", any_args)
  end

  it 'keeps a note until a group message that Telegram cannot delete is cleared' do
    commands.process(message('/note Список'))
    allow(telegram_bot).to receive(:delete_message).with(chat_id, 500).and_return(nil)
    allow(telegram_bot).to receive(:edit_message).with(chat_id, 500, 'Заметка #42 удалена.', []).and_return(nil, true)

    commands.process(private_message('/delnote 42'))
    expect(@store.note(chat_id, 42)).not_to be_nil
    commands.process(private_message('/delnote 42'))

    expect(@store.note(chat_id, 42)).to be_nil
    expect(telegram_bot).to have_received(:unpin_message).with(chat_id, 500).twice
  end

  it 'creates, reschedules and cancels group reminders privately, then delivers at the chosen minute' do
    commands.process(private_message('/remind 28.11.2026 9:05 Позвонить'))
    commands.process(private_message('/remind 29.11.2026 8:16 Отменить', id: 43))
    commands.process(private_message('/cancel 2'))
    commands.process(private_message('/editreminder 1 29.11.2026 8:15'))
    commands.process(private_message('/reminders'))
    expect(telegram_bot).to have_received(:send_message)
      .with('#1 · 29.11.2026 в 08:15 · Позвонить', chat_id: 99, parse_mode: nil)
    commands.process(private_message('/editreminder 1 29.11.2026 8:15 Позвонить бабушке'))

    due_at = Time.local(2026, 11, 29, 8, 15)
    commands.deliver_due(due_at - 1)
    expect(telegram_bot).not_to have_received(:send_message).with(anything, chat_id: chat_id, parse_mode: nil)
    commands.deliver_due(due_at)
    commands.deliver_due(due_at + 60)

    expect(telegram_bot).to have_received(:send_message)
      .with('🔔 Напоминание: Позвонить бабушке', chat_id: chat_id, parse_mode: nil).once
    expect(@store.reminders(chat_id)).to be_empty
  end

  it 'lists the available management commands in the private help' do
    expect(commands.private_help).to include('/editnote', '/unpin', '/delnote', '/remind', '/editreminder', '/cancel')
  end
end
