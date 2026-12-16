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

  def open(note_id, chat_id, replace: nil)
    note = @store.note(@group_id, note_id)
    return @bot.send_message('Заметка не найдена.', chat_id: chat_id, parse_mode: nil) unless note
    return publish_to_group(note) if chat_id == @group_id && !note['group_message_id']

    text, buttons = render(note, chat_id)
    if replace
      result = @bot.edit_message(chat_id, replace, text, buttons)
      return replace if result && result != :missing
    end

    @bot.publish_message(chat_id, text, buttons)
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

  def unpin(note_id)
    note = @store.note(@group_id, note_id)
    return 'Заметка не найдена.' unless note
    return 'Заметка пока не опубликована в группе.' unless note['group_message_id']

    result = @bot.unpin_message(@group_id, note['group_message_id'])
    if result == :missing
      @store.remember_group_message(@group_id, note_id, nil)
      return 'Сообщение заметки уже удалено из группы.'
    end

    result ? "Заметка ##{note_id} откреплена в группе." : 'Не удалось открепить заметку. Попробуйте ещё раз.'
  end

  def edit(note_id, body, revision: nil)
    note = @store.note(@group_id, note_id)
    return 'Заметка не найдена.' unless note
    if revision && note['revision'] != revision
      return 'Заметка уже изменилась. Откройте её заново и проверьте текст.'
    end
    return if body == note['body']

    items = checkbox_items(body.lines(chomp: true))
    enabled = enabled?(note)
    if enabled && items.size > MAX_CHECKBOXES
      return "В заметке можно использовать до #{MAX_CHECKBOXES} чекбоксов."
    end

    marks = updated_marks(note, body, items)
    note.merge!('body' => body, 'checkboxes' => enabled ? 1 : 0, 'checked_lines' => marks.join(','),
                'revision' => note['revision'] + 1)
    @store.update_note(@group_id, note_id, body, note['checkboxes'], note['checked_lines'])
    sync_group(note) if note['group_message_id']
    nil
  end

  def delete(note_id)
    note = @store.note(@group_id, note_id)
    return 'Заметка не найдена.' unless note

    if note['group_message_id'] && !remove_group_message(note)
      return 'Не удалось убрать сообщение заметки в группе. Попробуйте удалить заметку ещё раз.'
    end

    @store.delete_note(@group_id, note_id)
    "Заметка ##{note_id} удалена."
  end

  def handle_callback(query)
    data = query['data'].to_s
    action, group_id, note_id, line, state, revision, extra = data.split(':', -1)
    chat_id = query.dig('message', 'chat', 'id')
    if !@store || group_id != @group_id.to_s || !note_chat?(query) || !note_id&.match?(/\A[1-9]\d{0,9}\z/)
      return @bot.answer_callback(query['id'], 'Кнопка недоступна.')
    end

    case action
    when 'toggle'
      if line&.match?(/\A\d{1,3}\z/) && %w[0 1].include?(state) && !extra &&
         (revision.nil? || revision.match?(/\A\d{1,19}\z/))
        return toggle(query, note_id.to_i, line.to_i, state == '1', chat_id, revision.to_i)
      end
    when 'mode'
      if chat_id == @bot.admin_chat_id.to_i && %w[0 1].include?(line) && !state
        return change_mode(query, note_id.to_i, line == '1', chat_id)
      end
    when 'pin'
      return @bot.answer_callback(query['id'], pin(note_id.to_i)) if chat_id == @bot.admin_chat_id.to_i && !line
    when 'actions'
      if chat_id == @bot.admin_chat_id.to_i && !line
        note = @store.note(@group_id, note_id.to_i)
        return @bot.answer_callback(query['id'], 'Заметка не найдена.') unless note

        @bot.answer_callback(query['id'])
        return @bot.publish_message(chat_id, "Заметка ##{note_id}", owner_buttons(note['id'], enabled?(note)))
      end
    end

    @bot.answer_callback(query['id'], 'Кнопка недоступна.')
  end

  def sync_pending
    return unless @store

    @store.notes_to_sync(@group_id).each { |note| sync_group(note) }
  end

  private

  def remove_group_message(note)
    message_id = note['group_message_id']
    return true if @bot.delete_message(@group_id, message_id)

    unpinned = @bot.unpin_message(@group_id, message_id)
    return true if unpinned == :missing
    return false unless unpinned

    @bot.edit_message(@group_id, message_id, "Заметка ##{note['id']} удалена.", [])
  end

  def updated_marks(note, body, items)
    previous_marks = marked_lines(note)
    by_label = Hash.new { |hash, label| hash[label] = [] }
    checkbox_items(note['body'].lines(chomp: true)).each do |index, label|
      by_label[label] << previous_marks.include?(index)
    end
    explicit = marked_lines({ 'body' => body })
    items.filter_map do |index, label|
      previously_checked = by_label[label].shift
      checked = previously_checked.nil? ? explicit.include?(index) : previously_checked
      index if checked
    end
  end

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

  def toggle(query, note_id, line, checked, chat_id, revision)
    note = @store.note(@group_id, note_id)
    return @bot.answer_callback(query['id'], 'Пункт больше не доступен.') unless note && enabled?(note)
    if note['revision'] != revision
      return @bot.answer_callback(query['id'], 'Заметка изменилась. Откройте свежую карточку через /open.')
    end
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
    revision = note['revision'].positive? ? ":#{note['revision']}" : ''
    buttons = []
    text_lines = lines.map.with_index do |line, index|
      item = items[index]
      unless item
        marker = CHECKBOX.match(line)
        next marker ? "#{marker[1].delete_suffix('[')}#{marker[4]}" : line
      end

      checked = checked_lines.include?(index)
      label = "#{checked ? '✅' : '⬜'} #{item}"
      buttons << [{ text: label, callback_data: "toggle:#{@group_id}:#{id}:#{index}:#{checked ? 0 : 1}#{revision}" }]
      label
    end

    buttons.concat(owner_buttons(id, enabled, buttons.size)) if chat_id == @bot.admin_chat_id.to_i
    ["##{id} · #{text_lines.join("\n")}", buttons]
  end

  def owner_buttons(id, enabled, item_count = 0)
    mode = { text: enabled ? 'Без чекбоксов' : 'С чекбоксами',
             callback_data: "mode:#{@group_id}:#{id}:#{enabled ? 0 : 1}" }
    if item_count > MAX_CHECKBOXES - 2
      return [[mode], [{ text: 'Управление заметкой', callback_data: "actions:#{@group_id}:#{id}" }]]
    end

    pin = { text: '📌 Закрепить в группе', callback_data: "pin:#{@group_id}:#{id}" }
    [
      [{ text: '✏️ Изменить', callback_data: "edit:#{@group_id}:#{id}" }, mode],
      [pin, { text: 'Все заметки', callback_data: "notes:#{@group_id}:0" }]
    ]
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
