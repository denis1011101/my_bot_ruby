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
birthday_checker = BirthdayChecker.new(yaml_manager, telegram_bot)
reminder_checker = ReminderChecker.new(yaml_manager, telegram_bot)

family_chat_id = Integer(FAMILY_CHAT_ID, 10) unless FAMILY_CHAT_ID.to_s.empty?
abort 'FAMILY_CHAT_ID must be a negative Telegram group ID' if family_chat_id && !family_chat_id.negative?
family_store = FamilyStore.new(FAMILY_DB_PATH) if family_chat_id
family_commands = FamilyCommands.new(family_store, telegram_bot, family_chat_id)
command_processor = CommandProcessor.new(yaml_manager, telegram_bot, message_formatter,
                                         family_help: family_commands.private_help,
                                         family_buttons: family_commands.private_buttons)

def listen(telegram_bot, command_processor, family_commands, timeout:)
  timers = []
  success = telegram_bot.receive_messages(timeout: timeout) do |message, callback|
    if callback
      family_commands.handle_callback(callback)
      next true
    end

    next unless message&.dig('text').is_a?(String) && message.dig('from', 'id')
    next if message.dig('from', 'is_bot') || message['sender_chat']

    handled = family_commands.process(message)
    next handled unless handled.nil?

    chat = message.fetch('chat')
    next unless chat['type'] == 'private'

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
  [success, timers]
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
continuous = ARGV.include?('--poll')
begin
  FileUtils.mkdir_p('tmp')
  File.open('tmp/telegram_poll.lock', File::CREAT | File::RDWR, 0o600) do |lock|
    acquired = lock.flock(File::LOCK_EX | File::LOCK_NB)
    abort 'Another instance is already polling Telegram' if continuous && !acquired
    if acquired
      previous_minute = nil
      last_family_check = nil
      loop do
        minute = Time.now.to_i / 60
        if minute != previous_minute
          birthday_checker.check_birthdays
          reminder_checker.check_reminders
          family_commands.sync_notes
          start_send_telegram_message(telegram_bot, message_formatter, yaml_manager)
        end

        timeout = continuous ? [10, 60 - Time.now.sec].min : 0
        success, timer_commands = listen(telegram_bot, command_processor, family_commands, timeout: timeout)
        timers = timer_commands.map { |text| Thread.new { command_processor.process_command(text) } }
        now = Time.now
        if now.to_i / 60 != last_family_check
          family_commands.deliver_due(now)
          last_family_check = now.to_i / 60
        end
        break unless continuous

        previous_minute = minute
        sleep(2) unless success
      end
    end
  end
ensure
  family_store&.close
end

timers.each(&:value)
