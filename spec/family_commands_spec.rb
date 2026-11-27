# frozen_string_literal: true

require 'tmpdir'
require_relative '../lib/services/family_commands'
require_relative '../lib/services/family_store'

RSpec.describe FamilyCommands do
  let(:chat_id) { -10012345 }
  let(:telegram_bot) { instance_double(TelegramBot, admin_chat_id: '99', username: 'FamilyBot', send_message: true) }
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

  def message(text, id: 42, target: chat_id, author_id: 10)
    {
      'message_id' => id, 'date' => sent_at.to_i, 'text' => text,
      'chat' => { 'id' => target, 'type' => 'supergroup' }, 'from' => { 'id' => author_id }
    }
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
end
