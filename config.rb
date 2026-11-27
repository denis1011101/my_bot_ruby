# frozen_string_literal: true

ENV['TZ'] = 'Asia/Yekaterinburg'
TOKEN = ENV['TOKEN']
FILE = 'data/secrets/common_list.yml'
ADMIN_CHAT_ID = ENV['ADMIN_CHAT_ID']
FAMILY_CHAT_ID = ENV['FAMILY_CHAT_ID']
FAMILY_DB_PATH = ENV.fetch('FAMILY_DB_PATH', File.join(__dir__, 'data/family.sqlite3'))
