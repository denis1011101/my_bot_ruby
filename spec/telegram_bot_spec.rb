# frozen_string_literal: true

require 'rspec'
require_relative '../lib/services/telegram_bot'

RSpec.describe TelegramBot do
  let(:token) { 'test_token' }
  let(:admin_chat_id) { '123456' }
  let(:file) { 'data/secrets/common_list.yml' }
  let(:bot) { described_class.new(token, admin_chat_id, file) }

  it 'initializes with token, admin_chat_id, and file' do
    expect(bot.token).to eq(token)
    expect(bot.admin_chat_id).to eq(admin_chat_id)
    expect(bot.file).to eq(file)
  end

  it 'handles each update and resumes from the last handled update' do
    state = instance_double(StateManager)
    allow(StateManager).to receive(:new).and_return(state)
    allow(state).to receive(:read).with('update_id').and_return(40, 41)
    expect(state).to receive(:write).with('update_id', 41).ordered
    expect(state).to receive(:write).with('update_id', 42).ordered
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      [41, 42].each do |offset|
        stub.get("/bot#{token}/getUpdates") do |env|
          expect(env.params['offset']).to eq(offset.to_s)
          updates = (offset..42).map { |id| { update_id: id, message: { 'text' => "message #{id}" } } }
          [200, {}, JSON.generate(ok: true, result: updates)]
        end
      end
    end
    connection = Faraday.new { |builder| builder.adapter :test, stubs }
    allow(Faraday).to receive(:default_connection).and_return(connection)

    first_run = []
    bot.receive_messages do |message|
      first_run << message['text']
      message['text'] != 'message 42'
    end
    second_run = []
    bot.receive_messages { |message| second_run << message['text'] }

    expect(first_run).to eq(['message 41', 'message 42'])
    expect(second_run).to eq(['message 42'])
    stubs.verify_stubbed_calls
  end

  it 'uses plain text and the specified chat when replying to a group' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post("/bot#{token}/sendMessage") do |env|
        expect(JSON.parse(env.body)).to eq({ 'chat_id' => -100123, 'text' => 'Ключи <на полке>' })
        [200, {}, JSON.generate(ok: true, result: { message_id: 1 })]
      end
    end
    connection = Faraday.new { |builder| builder.adapter :test, stubs }
    allow(Faraday).to receive(:default_connection).and_return(connection)

    expect(bot.send_message('Ключи <на полке>', chat_id: -100123, parse_mode: nil)).to be(true)
    stubs.verify_stubbed_calls
  end

  it 'sends inline buttons together with formatted private help' do
    buttons = [[{ text: 'Заметки', callback_data: 'notes:-123:0' }]]
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post("/bot#{token}/sendMessage") do |env|
        expect(JSON.parse(env.body, symbolize_names: true)).to eq(
          chat_id: admin_chat_id, text: '<b>Семейный чат</b>', parse_mode: 'html',
          reply_markup: { inline_keyboard: buttons }
        )
        [200, {}, JSON.generate(ok: true, result: { message_id: 1 })]
      end
    end
    connection = Faraday.new { |builder| builder.adapter :test, stubs }
    allow(Faraday).to receive(:default_connection).and_return(connection)

    expect(bot.send_message('<b>Семейный чат</b>', buttons: buttons)).to be(true)
    stubs.verify_stubbed_calls
  end
end
