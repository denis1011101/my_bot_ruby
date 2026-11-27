# frozen_string_literal: true

require 'fileutils'
require_relative 'lib/services/yaml_manager'
require_relative 'lib/services/message_formatter'
require_relative 'lib/services/telegram_bot'
require_relative 'lib/services/command_processor'
require_relative 'lib/services/family_store'
require_relative 'lib/services/family_commands'
require_relative 'lib/services/birthday_checker'
require_relative 'lib/services/reminder_checker'
require_relative 'lib/services/shuffler'
require_relative 'lib/utils/logger'
require_relative 'config'

yaml_manager = YamlManager.new(FILE)
message_formatter = MessageFormatter.new
telegram_bot = TelegramBot.new(TOKEN, ADMIN_CHAT_ID, FILE)
command_processor = CommandProcessor.new(yaml_manager, telegram_bot, message_formatter)
birthday_checker = BirthdayChecker.new(yaml_manager, telegram_bot)
reminder_checker = ReminderChecker.new(yaml_manager, telegram_bot)

family_chat_id = Integer(FAMILY_CHAT_ID, 10) unless FAMILY_CHAT_ID.to_s.empty?
abort 'FAMILY_CHAT_ID must be a negative Telegram group ID' if family_chat_id && !family_chat_id.negative?
family_store = FamilyStore.new(FAMILY_DB_PATH) if family_chat_id
family_commands = FamilyCommands.new(family_store, telegram_bot, family_chat_id)

def listener(birthday_checker, reminder_checker, telegram_bot, command_processor, family_commands)
  birthday_checker.check_birthdays
  reminder_checker.check_reminders
  timers = []
  telegram_bot.receive_messages do |message|
    next unless message&.dig('text').is_a?(String) && message.dig('from', 'id')
    next if message.dig('from', 'is_bot') || message['sender_chat']

    chat = message.fetch('chat')
    next family_commands.process(message) unless chat['type'] == 'private'

    owner_id = telegram_bot.admin_chat_id.to_i
    next unless chat['id'] == owner_id && message['from']['id'] == owner_id

    text = message.fetch('text')
    if command_processor.timer_command?(text)
      timers << text
    else
      command_processor.process_command(text)
    end
    true
  end
  family_commands.deliver_due
  timers
end

def start_send_telegram_message(telegram_bot, message_formatter, yaml_manager)
  if valid_send_time?
    shuffler = Shuffler.new(yaml_manager)
    shuffled_words = shuffler.shuffle_some_words
    telegram_bot.send_message(message_formatter.format_message(shuffled_words, header: true))
  else
    Utils.log 'sleep'
  end
end

def force_send?
  v = ENV['FORCE_SEND']
  return false if v.nil?
  %w[1 true yes on].include?(v.downcase)
end

def valid_send_time?
  return true if force_send?
  now = Time.now
  now.hour.between?(11, 23) && now.min == 30 && (now.hour - 11).even?
end

timers = []
begin
  FileUtils.mkdir_p('tmp')
  File.open('tmp/telegram_poll.lock', File::CREAT | File::RDWR, 0o600) do |lock|
    if lock.flock(File::LOCK_EX | File::LOCK_NB)
      timers = listener(birthday_checker, reminder_checker, telegram_bot, command_processor, family_commands)
      start_send_telegram_message(telegram_bot, message_formatter, yaml_manager)
    end
  end
ensure
  family_store&.close
end

timers.map { |text| Thread.new { command_processor.process_command(text) } }.each(&:value)
