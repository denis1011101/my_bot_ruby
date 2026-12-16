# frozen_string_literal: true

require 'cgi/escape'

# Telegram text, navigation and inline keyboards for the private note dialog.
module FamilyNoteMenu
  PAGE_SIZE = 8
  ACTIONS = %w[notes new open edit save rewrite discard].freeze

  def menu_buttons
    [[{ text: '🗒 Заметки', callback_data: "notes:#{@group_id}:0" }, new_button]]
  end

  def handles?(query)
    ACTIONS.include?(query['data'].to_s.split(':').first)
  end

  def handle_callback(query)
    return unavailable(query) unless owner?(query.dig('message', 'chat'), query['from'])

    case query['data'].split(':', -1)
    in ['save' | 'discard' | 'rewrite' => action, token]
      draft_action(query, action, token)
    in [action, group, *args] if group == @group_id.to_s
      navigate(query, [action, *args])
    else
      unavailable(query)
    end
  end

  def list(page = 0)
    notes = @store.notes(@group_id)
    text = notes.empty? ? 'Заметок пока нет. Создайте первую.' : 'Семейные заметки. Выберите, какую открыть.'
    clear if @bot.publish_message(@owner_id, text, list_buttons(notes, page))
  end

  private

  def unavailable(query)
    @bot.answer_callback(query['id'], 'Кнопка недоступна.')
  end

  def navigate(query, path)
    case path
    in ['new'] then start
    in ['notes', /\A\d{1,10}\z/ => page] then list(page.to_i)
    in ['edit', /\A[1-9]\d{0,9}\z/ => id] then start(id.to_i)
    in ['open', /\A[1-9]\d{0,9}\z/ => id]
      clear
      @views.open(id.to_i, @owner_id)
    else return unavailable(query)
    end
    @bot.answer_callback(query['id'])
  end

  def list_buttons(notes, page)
    last = [(notes.length - 1) / PAGE_SIZE, 0].max
    page = [page, last].min
    rows = [[new_button]]
    notes.slice(page * PAGE_SIZE, PAGE_SIZE).each { |note| rows << [note_button(note)] }
    navigation = page_buttons(page, last)
    rows << navigation unless navigation.empty?
    rows
  end

  def page_buttons(page, last)
    navigation = []
    navigation << { text: '← Назад', callback_data: "notes:#{@group_id}:#{page - 1}" } if page.positive?
    navigation << { text: 'Дальше →', callback_data: "notes:#{@group_id}:#{page + 1}" } if page < last
    navigation
  end

  def new_button
    { text: '＋ Новая заметка', callback_data: "new:#{@group_id}" }
  end

  def note_button(note)
    text = note['body'].lines.first[0..39].strip
    callback_data = "open:#{@group_id}:#{note['id']}"
    { text: "##{note['id']} · #{text}", callback_data: }
  end

  def prompt_text(body)
    hint = 'Отправьте текст одним сообщением до 500 символов. Для списка пишите каждый пункт с новой строки.'
    return "Новая семейная заметка\n\n#{hint}" unless body

    "Пришлите исправленный текст целиком (до 500 символов). Исходный текст ниже.\n\n<pre>#{CGI.escapeHTML(body)}</pre>"
  end

  def preview_text(draft)
    question = if draft['note_id']
                 "Заменить текст заметки ##{draft['note_id']}? Если она опубликована, сообщение в группе обновится."
               else
                 'Сохранить в семейные заметки? В группе её можно будет открыть через /notes.'
               end
    "#{question}\n\n#{draft['body']}"
  end

  def preview_buttons(token)
    [
      ['Сохранить', "save:#{token}"],
      ['Исправить', "rewrite:#{token}"],
      ['Отмена', "discard:#{token}"]
    ].map { |text, data| { text:, callback_data: data } }.each_slice(2).to_a
  end
end
