# frozen_string_literal: true

require 'securerandom'
require_relative 'command_processor'
require_relative 'family_note_menu'

# One private conversation per owner and family. Only a confirmed preview changes a family note.
class FamilyNoteDialog
  include FamilyNoteMenu

  def initialize(store, bot, group_id, views)
    @store = store
    @bot = bot
    @group_id = group_id
    @owner_id = bot.admin_chat_id.to_i
    @views = views
  end

  def process(message)
    return false unless owner?(message['chat'], message['from'])

    text = message.fetch('text').strip
    if text.casecmp?('заметки') || text == '/start'
      list
      return true
    end
    return false if text.start_with?('/') && text != '/cancel'
    return false if CommandProcessor::COMMANDS.values.flatten.include?(text.split.first)

    process_draft(message, text)
  end

  def start(note_id = nil)
    note = @store.note(@group_id, note_id) if note_id
    return reply('Заметка не найдена.') if note_id && !note

    draft = { 'note_id' => note_id, 'revision' => note&.dig('revision') }
    prompt(draft, note&.dig('body'))
  end

  private

  def owner?(chat, from)
    chat&.dig('type') == 'private' && chat['id'] == @owner_id && from&.dig('id') == @owner_id && !from['is_bot']
  end

  def process_draft(message, text)
    draft = @store.note_draft(@group_id, @owner_id)
    return false unless draft

    if text == '/cancel' || text.casecmp?('отмена')
      discard
    else
      return false if draft['body']

      preview(draft, message)
    end
    true
  end

  def preview(draft, message)
    draft['body'] = message['text'].strip
    return reply('Нужен текст от 1 до 500 символов. Попробуйте ещё раз.') unless draft['body'].length.between?(1, 500)

    token = SecureRandom.hex(6)
    draft['token'] = token
    draft['message_id'] = message.fetch('message_id')
    return unless @bot.publish_message(@owner_id, preview_text(draft), preview_buttons(token))

    @store.save_note_draft(@group_id, @owner_id, draft)
  end

  def prompt(draft, body)
    token = SecureRandom.hex(6)
    draft['token'] = token
    buttons = [[{ text: 'Отмена', callback_data: "discard:#{token}" }]]
    return unless @bot.send_message(prompt_text(body), chat_id: @owner_id, buttons:)

    @store.save_note_draft(@group_id, @owner_id, draft)
  end

  def save_draft(draft)
    if draft['note_id']
      @views.edit(draft['note_id'], draft['body'], revision: draft['revision']) || draft['note_id']
    else
      @store.add(chat_id: @group_id, source_chat_id: @owner_id, source_message_id: draft['message_id'],
                 author_id: @owner_id, body: draft['body'])
    end
  end

  def confirm(draft, query)
    result = save_draft(draft)
    if result.is_a?(Integer)
      clear
      @bot.answer_callback(query['id'], 'Сохранено')
      @views.open(result, @owner_id, replace: query.dig('message', 'message_id'))
    else
      @bot.answer_callback(query['id'], result || 'Заметка уже удалена.')
    end
  end

  def clear
    @store.clear_note_draft(@group_id, @owner_id)
  end

  def discard
    clear
    @bot.publish_message(@owner_id, 'Отменено. Изменения не сохранены.', menu_buttons)
  end

  def reply(text)
    @bot.send_message(text, chat_id: @owner_id, parse_mode: nil)
  end

  def draft_action(query, action, token)
    draft = @store.note_draft(@group_id, @owner_id)
    unless draft && draft['token'] == token && (action == 'discard' || draft['body'])
      return @bot.answer_callback(query['id'], 'Черновик устарел. Откройте «Заметки» заново.')
    end

    return confirm(draft, query) if action == 'save'

    @bot.answer_callback(query['id'])
    action == 'discard' ? discard : rewrite(draft)
  end

  def rewrite(draft)
    body = draft.delete('body')
    draft.delete('message_id')
    prompt(draft, body)
  end
end
