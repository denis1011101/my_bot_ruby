# frozen_string_literal: true

require 'faraday'
require 'json'
require_relative 'yaml_manager'
require_relative 'state_manager'
require_relative '../utils/logger'

# Telegram API transport with a persisted polling cursor.
class TelegramBot
  UPDATE_LIMIT = 100

  attr_reader :token, :admin_chat_id, :file, :yaml_manager

  def initialize(token, admin_chat_id, file)
    @token = token
    @admin_chat_id = admin_chat_id
    @file = file
    @yaml_manager = YamlManager.new(file)
    @state_manager = StateManager.new
  end

  def send_message(message, chat_id: admin_chat_id, parse_mode: 'html')
    body = { chat_id: chat_id, text: message }
    body[:parse_mode] = parse_mode if parse_mode
    !request(:post, 'sendMessage', body: body).nil?
  end

  def username
    @username ||= request(:get, 'getMe')&.fetch('username', nil)
  end

  def receive_messages
    last_id = @state_manager.read('update_id')
    loop do
      params = { limit: UPDATE_LIMIT, allowed_updates: JSON.generate(['message']) }
      params[:offset] = last_id + 1 if last_id
      updates = request(:get, 'getUpdates', params: params)
      return unless updates.is_a?(Array)

      previous_id = last_id
      updates.each do |update|
        update_id = update.fetch('update_id')
        next if last_id && update_id <= last_id
        return false if yield(update['message']) == false

        @state_manager.write('update_id', update_id)
        last_id = update_id
      end
      return if updates.size < UPDATE_LIMIT || last_id == previous_id
    end
  end

  private

  def request(method, endpoint, params: {}, body: nil)
    response = Faraday.public_send(method, "https://api.telegram.org/bot#{token}/#{endpoint}") do |req|
      req.options.open_timeout = 3
      req.options.timeout = 8
      req.params.update(params)
      if body
        req.headers['Content-Type'] = 'application/json'
        req.body = JSON.generate(body)
      end
    end

    payload = JSON.parse(response.body)
    return payload['result'] if response.success? && payload.is_a?(Hash) && payload['ok']

    Utils.log "Telegram #{endpoint} failed (HTTP #{response.status})"
    nil
  rescue Faraday::Error, JSON::ParserError => e
    Utils.log "Telegram #{endpoint} failed (#{e.class})"
    nil
  end
end
