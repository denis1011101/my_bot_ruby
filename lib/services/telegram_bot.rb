# frozen_string_literal: true

require 'faraday'
require 'json'
require_relative 'yaml_manager'
require_relative 'state_manager'
require_relative '../utils/logger'

# Telegram API transport with a persisted polling cursor.
class TelegramBot
  UPDATE_LIMIT = 100
  MISSING_MESSAGES = {
    'pinChatMessage' => 'message to pin not found',
    'unpinChatMessage' => 'message to unpin not found',
    'editMessageText' => 'message to edit not found',
    'deleteMessage' => 'message to delete not found'
  }.freeze

  attr_reader :token, :admin_chat_id, :file, :yaml_manager

  def initialize(token, admin_chat_id, file)
    @token = token
    @admin_chat_id = admin_chat_id
    @file = file
    @yaml_manager = YamlManager.new(file)
    @state_manager = StateManager.new
  end

  def send_message(message, chat_id: admin_chat_id, parse_mode: 'html', buttons: nil)
    body = { chat_id: chat_id, text: message }
    body[:parse_mode] = parse_mode if parse_mode
    body[:reply_markup] = { inline_keyboard: buttons } if buttons
    !request(:post, 'sendMessage', body: body).nil?
  end

  def publish_message(chat_id, text, buttons)
    request(:post, 'sendMessage', body: { chat_id: chat_id, text: text, reply_markup: { inline_keyboard: buttons } })
      &.fetch('message_id', nil)
  end

  def edit_message(chat_id, message_id, text, buttons)
    request(:post, 'editMessageText', body: { chat_id: chat_id, message_id: message_id, text: text,
                                              reply_markup: { inline_keyboard: buttons } })
  end

  def pin_message(chat_id, message_id)
    request(:post, 'pinChatMessage', body: { chat_id: chat_id, message_id: message_id, disable_notification: true })
  end

  def unpin_message(chat_id, message_id)
    request(:post, 'unpinChatMessage', body: { chat_id: chat_id, message_id: message_id })
  end

  def delete_message(chat_id, message_id)
    request(:post, 'deleteMessage', body: { chat_id: chat_id, message_id: message_id })
  end

  def answer_callback(id, text = nil)
    body = { callback_query_id: id }
    body[:text] = text if text
    request(:post, 'answerCallbackQuery', body: body)
  end

  def username
    @username ||= request(:get, 'getMe')&.fetch('username', nil)
  end

  def receive_messages(timeout: 0)
    last_id = @state_manager.read('update_id')
    loop do
      params = { limit: UPDATE_LIMIT, timeout: timeout, allowed_updates: JSON.generate(%w[message callback_query]) }
      params[:offset] = last_id + 1 if last_id
      updates = request(:get, 'getUpdates', params: params)
      return false unless updates.is_a?(Array)

      previous_id = last_id
      updates.each do |update|
        update_id = update.fetch('update_id')
        next if last_id && update_id <= last_id
        return false if yield(update['message'], update['callback_query']) == false

        @state_manager.write('update_id', update_id)
        last_id = update_id
      end
      return true if updates.size < UPDATE_LIMIT || last_id == previous_id

      timeout = 0
    end
  end

  private

  def request(method, endpoint, params: {}, body: nil)
    response = Faraday.public_send(method, "https://api.telegram.org/bot#{token}/#{endpoint}") do |req|
      req.options.open_timeout = 3
      req.options.timeout = 8 + params.fetch(:timeout, 0)
      req.params.update(params)
      if body
        req.headers['Content-Type'] = 'application/json'
        req.body = JSON.generate(body)
      end
    end

    payload = JSON.parse(response.body)
    return payload['result'] if response.success? && payload.is_a?(Hash) && payload['ok']
    if response.status == 400 && payload.is_a?(Hash)
      description = payload['description'].to_s
      missing = MISSING_MESSAGES[endpoint]
      return :missing if missing && description.include?(missing)
      return true if endpoint == 'editMessageText' && description.include?('message is not modified')
      return true if endpoint == 'unpinChatMessage' && description.include?('message is not pinned')
    end

    Utils.log "Telegram #{endpoint} failed (HTTP #{response.status})"
    nil
  rescue Faraday::Error, JSON::ParserError => e
    Utils.log "Telegram #{endpoint} failed (#{e.class})"
    nil
  end
end
