# frozen_string_literal: true

require 'date'
require_relative 'family_note_views'

# Commands and notifications for the configured family chat.
class FamilyCommands
  COMMANDS = %w[help note notes open delnote remind reminders cancel].freeze
  PRIVATE_COMMANDS = %w[note notes open pin].freeze
  HELP = <<~TEXT.strip.freeze
    /note текст — сохранить заметку
    /notes — показать заметки
    /open ID — открыть заметку с кнопками
    /delnote ID — удалить заметку
    /remind завтра 19:00 текст — поставить напоминание
    /reminders — показать напоминания
    /cancel ID — отменить напоминание

    Для списка добавьте пункты с новой строки и нажмите «С чекбоксами» под заметкой.
    В /remind можно указать «сегодня», «завтра» или дату ДД.ММ.ГГГГ. Время Екатеринбурга.
  TEXT

  def initialize(store, telegram_bot, chat_id)
    @store = store
    @telegram_bot = telegram_bot
    @chat_id = chat_id
    @note_views = FamilyNoteViews.new(store, telegram_bot, chat_id)
  end

  def process(message)
    chat = message['chat']
    match = %r{\A/([a-z]+)(?:@([a-z0-9_]+))?(?:\s+(.+))?\z}mi.match(message['text'].strip)
    return unless match

    command, username, argument = match.captures
    command = command.downcase
    owner_id = @telegram_bot.admin_chat_id.to_i
    from_owner = message['from']['id'] == owner_id
    in_group = %w[group supergroup].include?(chat['type'])
    discovery = in_group && from_owner && command == 'chatid'
    group_command = in_group && chat['id'] == @chat_id && COMMANDS.include?(command)
    private_command = @store && chat['type'] == 'private' && chat['id'] == owner_id && from_owner &&
                      PRIVATE_COMMANDS.include?(command)
    return unless discovery || group_command || private_command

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

  def handle_callback(query)
    @note_views.handle_callback(query)
  end

  def sync_notes
    @note_views.sync_pending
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
    when 'notes' then show_notes(message['chat']['id'])
    when 'open', 'pin' then show_or_pin_note(command, argument, message['chat']['id'])
    when 'delnote', 'cancel' then remove(command, argument)
    when 'remind' then add_reminder(argument, message)
    when 'reminders' then show_reminders
    end
  end

  def add_note(body, message)
    chat_id = message.fetch('chat').fetch('id')
    unless valid_body?(body)
      return reply('Напишите /note и текст заметки (до 500 символов).', chat_id: chat_id)
    end

    id = add_record(message, body)
    @note_views.open(id, chat_id) if id
  end

  def add_reminder(argument, message)
    date, time, body = argument.split(/\s+/, 3)
    reference = Time.at(message.fetch('date'))
    due_at = reminder_time(date, time, reference)
    unless due_at && due_at > reference && valid_body?(body)
      return reply("Укажите будущие дату и время и текст до 500 символов.\nПример: /remind завтра 19:00 позвонить")
    end

    id = add_record(message, body, due_at: due_at.to_i)
    reply("🔔 ##{id} · #{format_time(due_at)}\n#{body}") if id
  end

  def add_record(message, body, due_at: nil)
    @store.add(chat_id: @chat_id, source_chat_id: message.fetch('chat').fetch('id'),
               source_message_id: message.fetch('message_id'), author_id: message.fetch('from').fetch('id'),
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

  def show_notes(chat_id)
    notes = @store.notes(@chat_id)
    show_list(notes.map { |note| "##{note['id']} · #{note['body']}" }, 'Заметок пока нет.', chat_id: chat_id)
  end

  def show_or_pin_note(command, argument, chat_id)
    unless valid_id?(argument)
      return reply("Укажите ID заметки. Пример: /#{command} 42", chat_id: chat_id)
    end

    id = argument.to_i
    if command == 'pin'
      reply(@note_views.pin(id), chat_id: chat_id)
    else
      @note_views.open(id, chat_id)
    end
  end

  def show_reminders
    reminders = @store.reminders(@chat_id)
    lines = reminders.map do |reminder|
      "##{reminder['id']} · #{format_time(Time.at(reminder['due_at']))} · #{reminder['body']}"
    end
    show_list(lines, 'Запланированных напоминаний нет.')
  end

  def show_list(lines, empty_message, chat_id: @chat_id)
    return reply(empty_message, chat_id: chat_id) if lines.empty?

    page = +''
    lines.each do |line|
      if page.bytesize + line.bytesize + 1 > 4000
        return false unless reply(page, chat_id: chat_id)

        page = +''
      end
      page << "\n" unless page.empty?
      page << line
    end
    reply(page, chat_id: chat_id)
  end

  def remove(command, argument)
    return reply("Укажите ID записи. Пример: /#{command} 42") unless valid_id?(argument)

    id = argument.to_i
    if command == 'cancel'
      reply(@store.cancel_reminder(@chat_id, id) ? "Напоминание ##{id} отменено." : 'Активное напоминание не найдено.')
    else
      reply(@note_views.delete(id) ? "Заметка ##{id} удалена." : 'Заметка не найдена.')
    end
  end

  def valid_id?(argument)
    argument.match?(/\A[1-9]\d{0,9}\z/)
  end

  def reply(text, chat_id: @chat_id)
    @telegram_bot.send_message(text, chat_id: chat_id, parse_mode: nil)
  end
end
