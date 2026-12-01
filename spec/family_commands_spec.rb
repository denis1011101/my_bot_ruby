# frozen_string_literal: true

require 'tmpdir'
require_relative '../lib/services/family_commands'
require_relative '../lib/services/family_store'

RSpec.describe FamilyCommands do
  let(:chat_id) { -10012345 }
  let(:telegram_bot) do
    instance_double(TelegramBot, admin_chat_id: '99', username: 'FamilyBot', send_message: true, publish_message: 500,
                                 edit_message: true, pin_message: true, unpin_message: true, answer_callback: true)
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
    expect(telegram_bot).to have_received(:publish_message).with(99, '#42 · Список покупок', [[mode_button], [pin_button]])
    commands.handle_callback(callback(pin_button[:callback_data], target: 99, author_id: 99, type: 'private'))
    commands.process(message('/pin 42', target: 99, author_id: 99, type: 'private'))

    expect(telegram_bot).to have_received(:publish_message).with(chat_id, '#42 · Список покупок', [[mode_button]]).once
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
      .with('Напишите /note и текст заметки (до 500 символов).', chat_id: 99, parse_mode: nil)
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
    expect(telegram_bot).to have_received(:unpin_message).with(chat_id, 500)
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

  it 'switches a plain note between text and checkboxes while keeping the checked items' do
    body = "Покупки\nМолоко\n- Хлеб"
    commands.process(message("/note #{body}"))
    enable = "mode:#{chat_id}:42:1"
    disable = "mode:#{chat_id}:42:0"
    expect(telegram_bot).to have_received(:publish_message)
      .with(chat_id, "#42 · #{body}", [[{ text: 'С чекбоксами', callback_data: enable }]])

    commands.handle_callback(callback(enable))
    commands.handle_callback(callback("toggle:#{chat_id}:42:1:1"))
    commands.handle_callback(callback(disable, target: 99, author_id: 99, type: 'private', message_id: 501))
    commands.handle_callback(callback("toggle:#{chat_id}:42:1:0"))
    expect(@store.note(chat_id, 42).values_at('body', 'checkboxes', 'checked_lines')).to eq([body, 0, '1'])
    expect(telegram_bot).to have_received(:edit_message)
      .with(chat_id, 500, "#42 · #{body}", [[{ text: 'С чекбоксами', callback_data: enable }]])

    commands.handle_callback(callback(enable))
    expect(@store.note(chat_id, 42).values_at('checkboxes', 'checked_lines')).to eq([1, '1'])
    expect(telegram_bot).to have_received(:edit_message)
      .with(chat_id, 500, "#42 · Покупки\n✅ Молоко\n⬜ Хлеб", any_args).twice
  end
end
