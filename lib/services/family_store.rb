# frozen_string_literal: true

require 'fileutils'
require 'sqlite3'

# SQLite storage for family records, scoped to the Telegram chat.
class FamilyStore
  LEGACY_COLUMNS = %w[chat_id id author_id body due_at sent_at].freeze
  PIN_COLUMNS = (LEGACY_COLUMNS + %w[group_message_id]).freeze
  COLUMNS = (PIN_COLUMNS + %w[checkboxes checked_lines]).freeze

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
        group_message_id INTEGER,
        group_sync_pending INTEGER NOT NULL DEFAULT 0,
        checkboxes INTEGER CHECK (checkboxes IN (0, 1)),
        checked_lines TEXT,
        PRIMARY KEY (chat_id, id)
      ) STRICT
    SQL
    @db.transaction(:immediate) do
      columns = @db.table_info('family_records').map { |column| column.fetch('name') }
      unless columns.include?('group_message_id')
        @db.execute('ALTER TABLE family_records ADD COLUMN group_message_id INTEGER')
      end
      unless columns.include?('group_sync_pending')
        @db.execute('ALTER TABLE family_records ADD COLUMN group_sync_pending INTEGER NOT NULL DEFAULT 0')
      end
      unless columns.include?('checkboxes')
        @db.execute('ALTER TABLE family_records ADD COLUMN checkboxes INTEGER CHECK (checkboxes IN (0, 1))')
      end
      unless columns.include?('checked_lines')
        @db.execute('ALTER TABLE family_records ADD COLUMN checked_lines TEXT')
      end
    end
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

  def note(chat_id, id)
    @db.get_first_row(<<~SQL, [chat_id, id])
      SELECT id, body, group_message_id, checkboxes, checked_lines
      FROM family_records WHERE chat_id = ? AND id = ? AND due_at IS NULL
    SQL
  end

  def update_checkboxes(chat_id, id, checkboxes, checked_lines)
    @db.execute(<<~SQL, [checkboxes, checked_lines, chat_id, id])
      UPDATE family_records SET checkboxes = ?, checked_lines = ?, group_sync_pending = (group_message_id IS NOT NULL)
      WHERE chat_id = ? AND id = ? AND due_at IS NULL
    SQL
  end

  def remember_group_message(chat_id, id, message_id)
    @db.execute(<<~SQL, [message_id, chat_id, id])
      UPDATE family_records SET group_message_id = ?, group_sync_pending = 0
      WHERE chat_id = ? AND id = ? AND due_at IS NULL
    SQL
  end

  def notes_to_sync(chat_id)
    @db.execute(<<~SQL, [chat_id])
      SELECT id, body, group_message_id, checkboxes, checked_lines
      FROM family_records WHERE chat_id = ? AND group_sync_pending = 1
    SQL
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
    @db.execute(<<~SQL)
      SELECT chat_id, id, author_id, body, due_at, sent_at, group_message_id, checkboxes, checked_lines
      FROM family_records ORDER BY chat_id, id
    SQL
  end

  def restore(records)
    @db.transaction(:immediate) do
      if @db.get_first_value('SELECT 1 FROM family_records LIMIT 1')
        raise ArgumentError, 'Restore requires an empty database'
      end

      records.each do |record|
        values = record.values_at(*COLUMNS) << (record['group_message_id'] ? 1 : 0)
        @db.execute(<<~SQL, values)
          INSERT INTO family_records (
            chat_id, id, author_id, body, due_at, sent_at, group_message_id, checkboxes, checked_lines, group_sync_pending
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        SQL
      end
    end
  end

  def close
    @db.close
  end
end
