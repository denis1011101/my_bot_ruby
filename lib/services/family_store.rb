# frozen_string_literal: true

require 'fileutils'
require 'sqlite3'

# SQLite storage for family records, scoped to the Telegram chat.
class FamilyStore
  COLUMNS = %w[chat_id id author_id body due_at sent_at].freeze

  def initialize(path)
    FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
    File.open(path, File::CREAT | File::WRONLY, 0o600).close
    @db = SQLite3::Database.new(path, results_as_hash: true)
    @db.busy_timeout = 5_000
    @db.execute(<<~SQL)
      CREATE TABLE IF NOT EXISTS family_records (
        chat_id INTEGER NOT NULL,
        id INTEGER NOT NULL CHECK (id > 0),
        author_id INTEGER NOT NULL CHECK (author_id > 0),
        body TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 500),
        due_at INTEGER,
        sent_at INTEGER CHECK (sent_at IS NULL OR due_at IS NOT NULL),
        PRIMARY KEY (chat_id, id)
      ) STRICT
    SQL
  end

  def add(chat_id:, id:, author_id:, body:, due_at: nil)
    @db.execute(<<~SQL, [chat_id, id, author_id, body, due_at])
      INSERT INTO family_records (chat_id, id, author_id, body, due_at)
      VALUES (?, ?, ?, ?, ?) ON CONFLICT (chat_id, id) DO NOTHING
    SQL
  end

  def notes(chat_id)
    @db.execute('SELECT id, body FROM family_records WHERE chat_id = ? AND due_at IS NULL ORDER BY id DESC', [chat_id])
  end

  def reminders(chat_id)
    @db.execute(<<~SQL, [chat_id])
      SELECT id, body, due_at FROM family_records
      WHERE chat_id = ? AND due_at IS NOT NULL AND sent_at IS NULL ORDER BY due_at, id
    SQL
  end

  def delete_note(chat_id, id)
    @db.execute('DELETE FROM family_records WHERE chat_id = ? AND id = ? AND due_at IS NULL', [chat_id, id])
    @db.changes.positive?
  end

  def cancel_reminder(chat_id, id)
    @db.execute(<<~SQL, [chat_id, id])
      DELETE FROM family_records WHERE chat_id = ? AND id = ? AND due_at IS NOT NULL AND sent_at IS NULL
    SQL
    @db.changes.positive?
  end

  def mark_sent(chat_id, id, at)
    @db.execute('UPDATE family_records SET sent_at = ? WHERE chat_id = ? AND id = ?', [at, chat_id, id])
  end

  def records
    @db.execute('SELECT chat_id, id, author_id, body, due_at, sent_at FROM family_records ORDER BY chat_id, id')
  end

  def restore(records)
    @db.transaction(:immediate) do
      if @db.get_first_value('SELECT 1 FROM family_records LIMIT 1')
        raise ArgumentError, 'Restore requires an empty database'
      end

      records.each do |record|
        @db.execute(<<~SQL, record.values_at(*COLUMNS))
          INSERT INTO family_records (chat_id, id, author_id, body, due_at, sent_at) VALUES (?, ?, ?, ?, ?, ?)
        SQL
      end
    end
  end

  def close
    @db.close
  end
end
