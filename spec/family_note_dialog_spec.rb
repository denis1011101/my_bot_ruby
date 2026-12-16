# frozen_string_literal: true

require 'tmpdir'
require 'timecop'
require_relative '../lib/services/family_commands'
require_relative '../lib/services/family_store'

RSpec.describe FamilyNoteDialog do
  let(:bot) { instance_double(TelegramBot, admin_chat_id: '99', answer_callback: true) }
  let(:group) { -10012345 }
  let(:owner) { { 'type' => 'private', 'id' => 99 } }
  let(:commands) { FamilyCommands.new(@store, bot, group) }

  around do |example|
    Dir.mktmpdir do |dir|
      @path = File.join(dir, 'family.sqlite3')
      @store = FamilyStore.new(@path)
      example.run
    ensure
      @store.close
    end
  end

  before do
    @buttons = commands.private_buttons
    allow(bot).to receive(:publish_message) do |chat, text, buttons|
      @text, @buttons = text, buttons if chat == 99
      500
    end
    allow(bot).to receive(:edit_message) do |chat, _id, text, buttons|
      @text, @buttons = text, buttons if chat == 99
      { 'message_id' => 500 }
    end
    allow(bot).to receive(:send_message) do |text, **options|
      @text, @buttons = text, options[:buttons] if options[:chat_id] == 99
      true
    end
  end

  def say(text, id = 42, chat: owner)
    commands.process('chat' => chat, 'from' => { 'id' => 99 }, 'message_id' => id, 'text' => text)
  end

  def button(label)
    @buttons.flatten.find { |item| item[:text].include?(label) }.fetch(:callback_data)
  end

  def click(data, chat: owner, sender: 99)
    commands.handle_callback('id' => 'click', 'data' => data, 'from' => { 'id' => sender },
                             'message' => { 'chat' => chat, 'message_id' => 500 })
  end

  it 'creates a shared note from help with a corrected preview, even across polling runs' do
    click(button('Заметки'))
    expect(@text).to include('пока нет')
    click(button('Новая заметка'))
    expect(say("Покупки\nХлеб")).to be(true)
    old_save = button('Сохранить')
    expect(@store.snapshot['records']).to be_empty
    click(button('Исправить'))
    expect(@text).to include("Покупки\nХлеб")
    say("Покупки\nХлеб\nСыр", 43)
    save = button('Сохранить')
    click(old_save)
    expect(@store.notes(group)).to be_empty

    @store.close
    @store = FamilyStore.new(@path)
    restarted = FamilyCommands.new(@store, bot, group)
    query = { 'id' => 'save', 'data' => save, 'from' => { 'id' => 99 },
              'message' => { 'chat' => owner, 'message_id' => 500 } }
    2.times { restarted.handle_callback(query) }
    expect(@store.notes(group)).to eq([{ 'id' => 1, 'body' => "Покупки\nХлеб\nСыр" }])
    expect(@text).to eq("#1 · Покупки\nХлеб\nСыр")
    expect(bot).not_to have_received(:publish_message).with(group, any_args)
    expect(bot).to have_received(:answer_callback).with('save', 'Сохранено').once
  end

  it 'opens and edits a published checklist without typing its ID or losing marks' do
    say("/note Еда\n- [x] Хлеб\n- [ ] Чай", chat: { 'type' => 'group', 'id' => group })
    say('Заметки')
    click(button('Еда'))
    click(button('Изменить'))
    expect(@text).to include("Еда\n- [x] Хлеб")
    say("Ужин\nЧай\nХлеб", 44)
    expect(@store.note(group, 42)['body']).to start_with('Еда')
    click(button('Сохранить'))
    expect(@store.note(group, 42).values_at('body', 'checked_lines')).to eq(["Ужин\nЧай\nХлеб", '2'])
    expect(bot).to have_received(:edit_message).with(group, 500, "#42 · Ужин\n⬜ Чай\n✅ Хлеб", any_args)
    click(button('Все заметки'))
    expect(button('Ужин')).to eq("open:#{group}:42")
  end

  it 'rejects a stale edit and never recreates a deleted note' do
    say('/note Первая')
    say('/editnote 1')
    say('Правка', 43)
    save = button('Сохранить')
    say('/editnote 1 Вторая')
    click(save)
    expect(@store.note(group, 1)['body']).to eq('Вторая')
    expect(bot).to have_received(:answer_callback).with('click', a_string_including('изменилась'))
    say('/delnote 1')
    click(save)
    expect(@store.notes(group)).to be_empty
    click("edit:#{group}:1")
    expect(@text).to include('не найдена')
  end

  it 'keeps draft actions private and separate from reminder and personal commands' do
    say('/note')
    expect(say('help')).to be_nil
    expect(say('t 5m')).to be_nil
    expect(say('Секрет', chat: { 'type' => 'private', 'id' => 77 })).to be_nil
    say('/cancel 1')
    say('Дом')
    save = button('Сохранить')
    click(save, sender: 77)
    click(save, chat: { 'id' => group, 'type' => 'supergroup' })
    click("new:#{group + 1}")
    click("#{save}:extra")
    expect(bot).to have_received(:answer_callback).with('click', 'Кнопка недоступна.').exactly(4).times
    expect(@store.notes(group)).to be_empty
    click(save)
    expect(@store.note(group, 1)['body']).to eq('Дом')
  end

  it 'supports retry and cancellation at both steps' do
    say('/note')
    click(button('Отмена'))
    expect(say('Лишний текст')).to be_nil
    say('/note')
    [' ', 'я' * 501].each do |text|
      say(text)
      expect(@text).to include('500')
    end
    say('я' * 500)
    save = button('Сохранить')
    click(button('Отмена'))
    click(save)
    expect(@store.notes(group)).to be_empty
    say('/note')
    expect(say('/cancel')).to be(true)
    expect(@store.note_draft(group, 99)).to be_nil
  end

  it 'expires previews after 15 minutes' do
    say('/note')
    say('Черновик')
    save = button('Сохранить')
    Timecop.travel(Time.now + 901) { click(save) }
    expect(@store.notes(group)).to be_empty
    expect(bot).to have_received(:answer_callback).with('click', a_string_including('устарел'))
  end

  it 'escapes only the formatted copy of the note and preserves the original through cancellation' do
    say('/note Чай < 5 & кофе')
    click(button('Изменить'))
    expect(@text).to include('<pre>Чай &lt; 5 &amp; кофе</pre>')
    say('Кофе < 3', 43)
    expect(@text).to include('Кофе < 3')
    click(button('Отмена'))
    expect(@store.note(group, 1)['body']).to eq('Чай < 5 & кофе')
  end

  it 'does not collect a reply when Telegram failed to deliver the prompt' do
    allow(bot).to receive(:send_message).and_return(false)
    say('/note')
    expect(say('Сообщение')).to be_nil
    expect(@store.note_draft(group, 99)).to be_nil
  end

  it 'paginates long lists and does not expose buttons to other chats' do
    9.times { |n| say("/note Текст #{n}", n + 1) }
    say('/notes')
    click(button('Дальше'))
    expect(button('Текст 0')).to eq("open:#{group}:1")
    click(button('Назад'))
    expect(button('Текст 8')).to eq("open:#{group}:9")
    click(button('Новая заметка'), chat: { 'type' => 'private', 'id' => 88 }, sender: 88)
    expect(@store.note_draft(group, 99)).to be_nil
  end

  it 'keeps editing available for 98 checkboxes within the keyboard limit' do
    say("/note Список\n#{(1..98).to_a.join("\n")}")
    click(button('С чекбоксами'))
    expect(@buttons.flatten.length).to eq(100)
    click(button('Управление заметкой'))
    click(button('Изменить'))
    expect(@text).to include("Список\n1\n2")
  end
end
