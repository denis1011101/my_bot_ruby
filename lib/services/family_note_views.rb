# frozen_string_literal: true

# Renders shared notes and handles the buttons on their Telegram messages.
class FamilyNoteViews
  CHECKBOX = /\A([ \t]*-[ \t]+\[)([ xX])(\][ \t]+)(\S.*)\z/
  MAX_CHECKBOXES = 98

  def initialize(store, bot, group_id)
    @store = store
    @bot = bot
    @group_id = group_id
  end

  def open(note_id, chat_id)
    note = @store.note(@group_id, note_id)
    return @bot.send_message('Заметка не найдена.', chat_id: chat_id, parse_mode: nil) unless note
    return publish_to_group(note) if chat_id == @group_id && !note['group_message_id']

    @bot.publish_message(chat_id, *render(note, chat_id))
  end

  def pin(note_id)
    note = @store.note(@group_id, note_id)
    return 'Заметка не найдена.' unless note

    message_id = note['group_message_id'] || publish_to_group(note)
    result = @bot.pin_message(@group_id, message_id) if message_id
    if result == :missing
      @store.remember_group_message(@group_id, note_id, nil)
      message_id = publish_to_group(note)
      result = message_id && @bot.pin_message(@group_id, message_id)
    end

    return "Заметка ##{note_id} закреплена в семейной группе." if result == true

    'Не удалось закрепить заметку. Проверьте, что бот может отправлять и закреплять сообщения в группе.'
  end

  def delete(note_id)
    note = @store.note(@group_id, note_id)
    return false unless note && @store.delete_note(@group_id, note_id)

    if (message_id = note['group_message_id'])
      @bot.unpin_message(@group_id, message_id)
      @bot.edit_message(@group_id, message_id, "Заметка ##{note_id} удалена.", [])
    end
    true
  end

  def handle_callback(query)
    data = query['data'].to_s
    action, group_id, note_id, line, state = data.split(':', -1)
    chat_id = query.dig('message', 'chat', 'id')
    if !@store || group_id != @group_id.to_s || !note_chat?(query) || !note_id&.match?(/\A[1-9]\d{0,9}\z/)
      return @bot.answer_callback(query['id'], 'Кнопка недоступна.')
    end

    case action
    when 'toggle'
      if line&.match?(/\A\d{1,3}\z/) && %w[0 1].include?(state)
        return toggle(query, note_id.to_i, line.to_i, state == '1', chat_id)
      end
    when 'mode'
      return change_mode(query, note_id.to_i, line == '1', chat_id) if %w[0 1].include?(line) && !state
    when 'pin'
      return @bot.answer_callback(query['id'], pin(note_id.to_i)) if chat_id == @bot.admin_chat_id.to_i && !line
    end

    @bot.answer_callback(query['id'], 'Кнопка недоступна.')
  end

  def sync_pending
    return unless @store

    @store.notes_to_sync(@group_id).each { |note| sync_group(note) }
  end

  private

  def note_chat?(query)
    return false unless query.dig('from', 'id') && !query.dig('from', 'is_bot')

    chat = query.dig('message', 'chat') || {}
    case chat['type']
    when 'private'
      chat['id'] == @bot.admin_chat_id.to_i && query['from']['id'] == chat['id']
    when 'group', 'supergroup'
      chat['id'] == @group_id
    end
  end

  def toggle(query, note_id, line, checked, chat_id)
    note = @store.note(@group_id, note_id)
    return @bot.answer_callback(query['id'], 'Пункт больше не доступен.') unless note && enabled?(note)
    unless checkbox_items(note['body'].lines(chomp: true)).key?(line)
      return @bot.answer_callback(query['id'], 'Пункт больше не доступен.')
    end

    previous = marked_lines(note)
    updated = checked ? previous | [line] : previous - [line]
    save_checkbox_state(query, note, chat_id, enabled: true, marks: updated, changed: previous != updated)
  end

  def change_mode(query, note_id, enabled, chat_id)
    note = @store.note(@group_id, note_id)
    return @bot.answer_callback(query['id'], 'Заметка не найдена.') unless note
    if enabled && checkbox_items(note['body'].lines(chomp: true)).size > MAX_CHECKBOXES
      return @bot.answer_callback(query['id'], "В заметке можно включить до #{MAX_CHECKBOXES} чекбоксов.")
    end

    save_checkbox_state(query, note, chat_id, enabled: enabled, marks: marked_lines(note), changed: enabled?(note) != enabled)
  end

  def save_checkbox_state(query, note, chat_id, enabled:, marks:, changed:)
    if changed
      note['checkboxes'] = enabled ? 1 : 0
      note['checked_lines'] = marks.sort.join(',')
      @store.update_checkboxes(@group_id, note['id'], note['checkboxes'], note['checked_lines'])
    end
    @bot.answer_callback(query['id'])

    message_id = query.dig('message', 'message_id')
    if chat_id == @group_id && message_id == note['group_message_id']
      sync_group(note)
    else
      @bot.edit_message(chat_id, message_id, *render(note, chat_id))
      sync_group(note) if changed && note['group_message_id']
    end
  end

  def sync_group(note)
    message_id = note.fetch('group_message_id')
    result = @bot.edit_message(@group_id, message_id, *render(note, @group_id))
    @store.remember_group_message(@group_id, note['id'], result == :missing ? nil : message_id) if result
  end

  def publish_to_group(note)
    message_id = @bot.publish_message(@group_id, *render(note, @group_id))
    @store.remember_group_message(@group_id, note['id'], message_id) if message_id
    message_id
  end

  def render(note, chat_id)
    id = note['id']
    enabled = enabled?(note)
    lines = note.fetch('body').lines(chomp: true)
    items = enabled ? checkbox_items(lines) : {}
    checked_lines = marked_lines(note)
    buttons = []
    text_lines = lines.map.with_index do |line, index|
      item = items[index]
      unless item
        marker = CHECKBOX.match(line)
        next marker ? "#{marker[1].delete_suffix('[')}#{marker[4]}" : line
      end

      checked = checked_lines.include?(index)
      label = "#{checked ? '✅' : '⬜'} #{item}"
      buttons << [{ text: label, callback_data: "toggle:#{@group_id}:#{id}:#{index}:#{checked ? 0 : 1}" }]
      label
    end

    buttons << [{ text: enabled ? 'Без чекбоксов' : 'С чекбоксами', callback_data: "mode:#{@group_id}:#{id}:#{enabled ? 0 : 1}" }]
    if chat_id == @bot.admin_chat_id.to_i
      buttons << [{ text: '📌 Закрепить в группе', callback_data: "pin:#{@group_id}:#{id}" }]
    end
    ["##{id} · #{text_lines.join("\n")}", buttons]
  end

  def enabled?(note)
    return note['checkboxes'] == 1 unless note['checkboxes'].nil?

    note['body'].lines(chomp: true).any? { |line| CHECKBOX.match?(line) }
  end

  def marked_lines(note)
    if note['checked_lines']
      return note['checked_lines'].split(',').filter_map { |line| Integer(line, 10, exception: false) }
    end

    note['body'].lines(chomp: true).each_with_index.filter_map do |line, index|
      marker = CHECKBOX.match(line)
      index if marker && marker[2] != ' '
    end
  end

  def checkbox_items(lines)
    explicit = lines.each_with_index.filter_map do |line, index|
      marker = CHECKBOX.match(line)
      [index, marker[4]] if marker
    end
    return explicit.to_h unless explicit.empty?

    indexes = lines.each_index.reject { |index| lines[index].strip.empty? }
    indexes.shift if indexes.size > 1
    indexes.to_h { |index| [index, lines[index].strip.sub(/\A-[ \t]+/, '')] }
  end
end
