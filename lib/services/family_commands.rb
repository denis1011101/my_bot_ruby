# frozen_string_literal: true

require 'date'
require_relative 'family_note_dialog'
require_relative 'family_note_views'

# Commands and notifications for the configured family chat.
class FamilyCommands
  COMMANDS = %w[help note notes open delnote remind reminders cancel].freeze
  HELP_COMMANDS = {
    'note' => '/note текст — сохранить заметку',
    'notes' => '/notes — показать заметки',
    'open' => '/open ID — открыть заметку с кнопками',
    'editnote' => '/editnote ID новый текст — изменить заметку',
    'pin' => '/pin ID — закрепить заметку в группе',
    'unpin' => '/unpin ID — открепить заметку в группе',
    'delnote' => '/delnote ID — удалить заметку',
    'remind' => '/remind завтра 19:00 текст — поставить напоминание в группу',
    'reminders' => '/reminders — показать запланированные напоминания',
    'editreminder' => '/editreminder ID завтра 19:30 — перенести напоминание. Можно добавить новый текст.',
    'cancel' => '/cancel ID — отменить напоминание'
  }.freeze
  PRIVATE_COMMANDS = HELP_COMMANDS.keys.freeze
  HELP_TIPS = <<~TEXT.strip.freeze
    Для списка напишите заголовок и каждый пункт с новой строки. В личке откройте заметку и нажмите «С чекбоксами».
    Для напоминания укажите «сегодня», «завтра» или дату ДД.ММ.ГГГГ и время ЧЧ:ММ по Екатеринбургу.
  TEXT

  def initialize(store, telegram_bot, chat_id)
    @store = store
    @telegram_bot = telegram_bot
    @chat_id = chat_id
    @note_views = FamilyNoteViews.new(store, telegram_bot, chat_id)
    @dialog = FamilyNoteDialog.new(store, telegram_bot, chat_id, @note_views) if store
  end

  def process(message)
    chat = message['chat']
    return true if @dialog&.process(message)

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
    return @dialog.handle_callback(query) if @dialog&.handles?(query)

    @note_views.handle_callback(query)
  end

  def sync_notes
    @note_views.sync_pending
  end

  def private_help
    return unless @store

    "Нажмите «Заметки», чтобы создать или изменить заметку.\n\n#{help_text(PRIVATE_COMMANDS)}"
  end

  def private_buttons
    @dialog&.menu_buttons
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

  def help_text(commands)
    lines = commands.filter_map { |command| HELP_COMMANDS[command] }
    "#{lines.join("\n")}\n\n#{HELP_TIPS}"
  end

  def run_command(command, argument, message)
    chat_id = message.fetch('chat').fetch('id')
    case command
    when 'help' then reply(help_text(COMMANDS), chat_id: chat_id)
    when 'note' then add_note(argument, message)
    when 'notes' then show_notes(chat_id)
    when 'editnote' then edit_note(argument, chat_id)
    when 'open', 'pin', 'unpin', 'delnote' then manage_note(command, argument, chat_id)
    when 'cancel' then cancel_reminder(argument, chat_id)
    when 'remind' then save_reminder(argument, message)
    when 'editreminder' then edit_reminder(argument, message, chat_id)
    when 'reminders' then show_reminders(chat_id)
    end
  end

  def add_note(body, message)
    chat_id = message.fetch('chat').fetch('id')
    return @dialog.start if body.empty? && chat_id != @chat_id

    unless valid_body?(body)
      return reply('Напишите /note и текст заметки (до 500 символов).', chat_id: chat_id)
    end

    id = add_record(message, body)
    @note_views.open(id, chat_id) if id
  end

  def edit_reminder(argument, message, chat_id)
    id, schedule = argument.split(/\s+/, 2)
    unless valid_id?(id)
      return reply('Укажите ID напоминания. Пример: /editreminder 42 завтра 19:30', chat_id: chat_id)
    end

    reminder = @store.reminder(@chat_id, id.to_i)
    return reply('Активное напоминание не найдено.', chat_id: chat_id) unless reminder

    save_reminder(schedule.to_s, message, id: id.to_i, existing_body: reminder['body'])
  end

  def save_reminder(argument, message, id: nil, existing_body: nil)
    date, time, body = argument.split(/\s+/, 3)
    body ||= existing_body
    chat_id = message.fetch('chat').fetch('id')
    reference = Time.at(message.fetch('date'))
    due_at = reminder_time(date, time, reference)
    unless due_at && due_at > reference && valid_body?(body)
      example = id ? "/editreminder #{id} завтра 19:30" : '/remind завтра 19:00 позвонить'
      return reply("Укажите будущие дату и время и текст до 500 символов.\nПример: #{example}", chat_id: chat_id)
    end

    if id
      unless @store.update_reminder(@chat_id, id, due_at.to_i, body)
        return reply('Активное напоминание не найдено.', chat_id: chat_id)
      end
    else
      id = add_record(message, body, due_at: due_at.to_i)
    end
    reply("🔔 ##{id} · #{format_time(due_at)}\n#{body}", chat_id: chat_id) if id
  end

  def add_record(message, body, due_at: nil)
    @store.add(chat_id: @chat_id, source_chat_id: message.fetch('chat').fetch('id'),
               source_message_id: message.fetch('message_id'), author_id: message.fetch('from').fetch('id'),
               body: body, due_at: due_at)
  end

  def reminder_time(date, time, reference)
    return unless date && time&.match?(/\A(?:[01]?\d|2[0-3]):[0-5]\d\z/)

    day = case date.downcase
          when 'сегодня' then reference.to_date
          when 'завтра' then reference.to_date + 1
          else
            return unless date.match?(/\A\d{1,2}\.\d{1,2}\.\d{4}\z/)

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
    return @dialog.list if chat_id != @chat_id

    notes = @store.notes(@chat_id)
    show_list(notes.map { |note| "##{note['id']} · #{note['body']}" }, 'Заметок пока нет.', chat_id: chat_id)
  end

  def edit_note(argument, chat_id)
    id, body = argument.split(/\s+/, 2)
    return @dialog.list if argument.empty?
    return @dialog.start(id.to_i) if valid_id?(id) && !body

    unless valid_id?(id) && valid_body?(body)
      return reply('Укажите ID и новый текст (до 500 символов). Пример: /editnote 42 Список покупок', chat_id: chat_id)
    end

    error = @note_views.edit(id.to_i, body)
    return reply(error, chat_id: chat_id) if error

    @note_views.open(id.to_i, chat_id)
  end

  def manage_note(command, argument, chat_id)
    unless valid_id?(argument)
      return reply("Укажите ID заметки. Пример: /#{command} 42", chat_id: chat_id)
    end

    id = argument.to_i
    case command
    when 'open' then @note_views.open(id, chat_id)
    when 'pin' then reply(@note_views.pin(id), chat_id: chat_id)
    when 'unpin' then reply(@note_views.unpin(id), chat_id: chat_id)
    when 'delnote' then reply(@note_views.delete(id), chat_id: chat_id)
    end
  end

  def show_reminders(chat_id)
    reminders = @store.reminders(@chat_id)
    lines = reminders.map do |reminder|
      "##{reminder['id']} · #{format_time(Time.at(reminder['due_at']))} · #{reminder['body']}"
    end
    show_list(lines, 'Запланированных напоминаний нет.', chat_id: chat_id)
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

  def cancel_reminder(argument, chat_id)
    unless valid_id?(argument)
      return reply('Укажите ID напоминания. Пример: /cancel 42', chat_id: chat_id)
    end

    id = argument.to_i
    text = @store.cancel_reminder(@chat_id, id) ? "Напоминание ##{id} отменено." : 'Активное напоминание не найдено.'
    reply(text, chat_id: chat_id)
  end

  def valid_id?(argument)
    argument&.match?(/\A[1-9]\d{0,9}\z/)
  end

  def reply(text, chat_id: @chat_id)
    @telegram_bot.send_message(text, chat_id: chat_id, parse_mode: nil)
  end
end
