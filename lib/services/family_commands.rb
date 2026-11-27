# frozen_string_literal: true

require 'date'

# Commands and notifications for the configured family chat.
class FamilyCommands
  COMMANDS = %w[help note notes delnote remind reminders cancel].freeze
  HELP = <<~TEXT.strip.freeze
    /note текст — сохранить заметку
    /notes — показать заметки
    /delnote ID — удалить заметку
    /remind завтра 19:00 текст — поставить напоминание
    /reminders — показать напоминания
    /cancel ID — отменить напоминание

    В /remind можно указать «сегодня», «завтра» или дату ДД.ММ.ГГГГ. Время Екатеринбурга.
  TEXT

  def initialize(store, telegram_bot, chat_id)
    @store = store
    @telegram_bot = telegram_bot
    @chat_id = chat_id
  end

  def process(message)
    chat = message['chat']
    return unless %w[group supergroup].include?(chat['type'])

    match = %r{\A/([a-z]+)(?:@([a-z0-9_]+))?(?:\s+(.+))?\z}mi.match(message['text'].strip)
    return unless match

    command, username, argument = match.captures
    command = command.downcase
    discovery = command == 'chatid' && message['from']['id'] == @telegram_bot.admin_chat_id.to_i
    return unless discovery || (chat['id'] == @chat_id && COMMANDS.include?(command))

    if username
      bot_username = @telegram_bot.username
      return false unless bot_username
      return unless bot_username.casecmp?(username)
    end

    if discovery
      @telegram_bot.send_message("ID группы: #{chat['id']}", parse_mode: nil)
    else
      run_command(command, argument.to_s.strip, message)
    end
    true
  end

  def deliver_due(now = Time.now)
    return unless @store

    @store.reminders(@chat_id).each do |reminder|
      break if reminder['due_at'] > now.to_i
      break unless reply("🔔 Напоминание: #{reminder['body']}")

      @store.mark_sent(@chat_id, reminder['id'], Time.now.to_i)
    end
  end

  private

  def run_command(command, argument, message)
    case command
    when 'help' then reply(HELP)
    when 'note' then add_note(argument, message)
    when 'notes' then show_notes
    when 'delnote', 'cancel' then remove(command, argument)
    when 'remind' then add_reminder(argument, message)
    when 'reminders' then show_reminders
    end
  end

  def add_note(body, message)
    return reply('Напишите /note и текст заметки (до 500 символов).') unless valid_body?(body)

    add_record(message, body)
    reply("Заметка ##{message['message_id']} сохранена.")
  end

  def add_reminder(argument, message)
    date, time, body = argument.split(/\s+/, 3)
    reference = Time.at(message.fetch('date'))
    due_at = reminder_time(date, time, reference)
    unless due_at && due_at > reference && valid_body?(body)
      return reply("Укажите будущие дату и время и текст до 500 символов.\nПример: /remind завтра 19:00 позвонить")
    end

    add_record(message, body, due_at: due_at.to_i)
    reply("🔔 ##{message['message_id']} · #{format_time(due_at)}\n#{body}")
  end

  def add_record(message, body, due_at: nil)
    @store.add(chat_id: @chat_id, id: message.fetch('message_id'), author_id: message.fetch('from').fetch('id'),
               body: body, due_at: due_at)
  end

  def reminder_time(date, time, reference)
    return unless date && time&.match?(/\A(?:[01]\d|2[0-3]):[0-5]\d\z/)

    day = case date.downcase
          when 'сегодня' then reference.to_date
          when 'завтра' then reference.to_date + 1
          else
            return unless date.match?(/\A\d{2}\.\d{2}\.\d{4}\z/)

            Date.strptime(date, '%d.%m.%Y')
          end
    hour, minute = time.split(':').map(&:to_i)
    Time.local(day.year, day.month, day.day, hour, minute)
  rescue Date::Error
    nil
  end

  def valid_body?(body)
    body&.length&.between?(1, 500)
  end

  def format_time(time)
    time.strftime('%d.%m.%Y в %H:%M')
  end

  def show_notes
    notes = @store.notes(@chat_id)
    show_list(notes.map { |note| "##{note['id']} · #{note['body']}" }, 'Заметок пока нет.')
  end

  def show_reminders
    reminders = @store.reminders(@chat_id)
    lines = reminders.map do |reminder|
      "##{reminder['id']} · #{format_time(Time.at(reminder['due_at']))} · #{reminder['body']}"
    end
    show_list(lines, 'Запланированных напоминаний нет.')
  end

  def show_list(lines, empty_message)
    return reply(empty_message) if lines.empty?

    page = +''
    lines.each do |line|
      if page.bytesize + line.bytesize + 1 > 4000
        return false unless reply(page)

        page = +''
      end
      page << "\n" unless page.empty?
      page << line
    end
    reply(page)
  end

  def remove(command, argument)
    return reply("Укажите ID записи. Пример: /#{command} 42") unless argument.match?(/\A[1-9]\d{0,9}\z/)

    id = argument.to_i
    if command == 'cancel'
      reply(@store.cancel_reminder(@chat_id, id) ? "Напоминание ##{id} отменено." : 'Активное напоминание не найдено.')
    else
      reply(@store.delete_note(@chat_id, id) ? "Заметка ##{id} удалена." : 'Заметка не найдена.')
    end
  end

  def reply(text)
    @telegram_bot.send_message(text, chat_id: @chat_id, parse_mode: nil)
  end
end
