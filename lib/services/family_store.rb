# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'sqlite3'

# SQLite storage for family records, scoped to the Telegram chat.
class FamilyStore
  LEGACY_COLUMNS = %w[chat_id id author_id body due_at sent_at].freeze
  PIN_COLUMNS = (LEGACY_COLUMNS + %w[group_message_id]).freeze
  CHECKBOX_COLUMNS = (PIN_COLUMNS + %w[checkboxes checked_lines]).freeze
  COLUMNS = (CHECKBOX_COLUMNS + %w[revision]).freeze
  SOURCE_COLUMNS = %w[chat_id id source_chat_id source_message_id].freeze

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
        revision INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (chat_id, id)
      ) STRICT
    SQL
    # Private drafts survive one-shot polling runs and stay out of family snapshots.
    @db.execute(<<~SQL)
      CREATE TABLE IF NOT EXISTS note_drafts (
        group_id INTEGER NOT NULL,
        owner_id INTEGER NOT NULL,
        data TEXT NOT NULL,
        expires_at INTEGER NOT NULL,
        PRIMARY KEY (group_id, owner_id)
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
      unless columns.include?('revision')
        @db.execute('ALTER TABLE family_records ADD COLUMN revision INTEGER NOT NULL DEFAULT 0')
      end
      create_sources unless @db.table_info('family_record_sources').any?
      import_existing_sources
    end
  end

  def add(chat_id:, source_chat_id:, source_message_id:, author_id:, body:, due_at: nil)
    @db.transaction(:immediate) do
      source = [chat_id, source_chat_id, source_message_id]
      id = @db.get_first_value(<<~SQL, source)
        SELECT id FROM family_record_sources WHERE chat_id = ? AND source_chat_id = ? AND source_message_id = ?
      SQL
      next @db.get_first_value('SELECT id FROM family_records WHERE chat_id = ? AND id = ?', [chat_id, id]) if id

      last_id = @db.get_first_value('SELECT max(id) FROM family_record_sources WHERE chat_id = ?', [chat_id]).to_i
      id = chat_id == source_chat_id ? [source_message_id, last_id + 1].max : last_id + 1
      @db.execute('INSERT INTO family_record_sources VALUES (?, ?, ?, ?)', [chat_id, id, source_chat_id, source_message_id])
      @db.execute(<<~SQL, [chat_id, id, author_id, body, due_at])
        INSERT INTO family_records (chat_id, id, author_id, body, due_at) VALUES (?, ?, ?, ?, ?)
      SQL
      id
    end
  end

  def notes(chat_id)
    @db.execute('SELECT id, body FROM family_records WHERE chat_id = ? AND due_at IS NULL ORDER BY id DESC', [chat_id])
  end

  def save_note_draft(group_id, owner_id, draft)
    @db.execute(<<~SQL, [group_id, owner_id, JSON.generate(draft), Time.now.to_i + 900])
      INSERT OR REPLACE INTO note_drafts (group_id, owner_id, data, expires_at) VALUES (?, ?, ?, ?)
    SQL
  end

  def note_draft(group_id, owner_id)
    @db.execute('DELETE FROM note_drafts WHERE expires_at <= ?', [Time.now.to_i])
    data = @db.get_first_value('SELECT data FROM note_drafts WHERE group_id = ? AND owner_id = ?', [group_id, owner_id])
    JSON.parse(data) if data
  end

  def clear_note_draft(group_id, owner_id)
    @db.execute('DELETE FROM note_drafts WHERE group_id = ? AND owner_id = ?', [group_id, owner_id])
  end

  def note(chat_id, id)
    @db.get_first_row(<<~SQL, [chat_id, id])
      SELECT id, body, group_message_id, checkboxes, checked_lines, revision
      FROM family_records WHERE chat_id = ? AND id = ? AND due_at IS NULL
    SQL
  end

  def update_checkboxes(chat_id, id, checkboxes, checked_lines)
    @db.execute(<<~SQL, [checkboxes, checked_lines, chat_id, id])
      UPDATE family_records SET checkboxes = ?, checked_lines = ?, group_sync_pending = (group_message_id IS NOT NULL)
      WHERE chat_id = ? AND id = ? AND due_at IS NULL
    SQL
  end

  def update_note(chat_id, id, body, checkboxes, checked_lines)
    @db.execute(<<~SQL, [body, checkboxes, checked_lines, chat_id, id])
      UPDATE family_records SET body = ?, checkboxes = ?, checked_lines = ?, revision = revision + 1,
                                group_sync_pending = (group_message_id IS NOT NULL)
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
      SELECT id, body, group_message_id, checkboxes, checked_lines, revision
      FROM family_records WHERE chat_id = ? AND group_sync_pending = 1
    SQL
  end

  def reminders(chat_id)
    @db.execute(<<~SQL, [chat_id])
      SELECT id, body, due_at FROM family_records
      WHERE chat_id = ? AND due_at IS NOT NULL AND sent_at IS NULL ORDER BY due_at, id
    SQL
  end

  def reminder(chat_id, id)
    @db.get_first_row(<<~SQL, [chat_id, id])
      SELECT body FROM family_records WHERE chat_id = ? AND id = ? AND due_at IS NOT NULL AND sent_at IS NULL
    SQL
  end

  def update_reminder(chat_id, id, due_at, body)
    @db.execute(<<~SQL, [due_at, body, chat_id, id])
      UPDATE family_records SET due_at = ?, body = ?
      WHERE chat_id = ? AND id = ? AND due_at IS NOT NULL AND sent_at IS NULL
    SQL
    @db.changes.positive?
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
      SELECT chat_id, id, author_id, body, due_at, sent_at, group_message_id, checkboxes, checked_lines, revision
      FROM family_records ORDER BY chat_id, id
    SQL
  end

  def snapshot
    @db.transaction do
      sources = @db.execute('SELECT chat_id, id, source_chat_id, source_message_id FROM family_record_sources ORDER BY chat_id, id')
      { 'version' => 5, 'records' => records, 'sources' => sources }
    end
  end

  def restore(records, sources: nil)
    @db.transaction(:immediate) do
      if @db.get_first_value('SELECT 1 FROM family_record_sources LIMIT 1')
        raise ArgumentError, 'Restore requires an empty database'
      end

      records.each do |record|
        values = record.values_at(*CHECKBOX_COLUMNS) + [record.fetch('revision', 0), record['group_message_id'] ? 1 : 0]
        @db.execute(<<~SQL, values)
          INSERT INTO family_records (
            chat_id, id, author_id, body, due_at, sent_at, group_message_id, checkboxes, checked_lines,
            revision, group_sync_pending
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        SQL
      end
      restore_sources(sources)
    end
  end

  def close
    @db.close
  end

  private

  def create_sources
    # Keep only the IDs after deletion so a replay cannot recreate the record.
    @db.execute(<<~SQL)
      CREATE TABLE family_record_sources (
        chat_id INTEGER NOT NULL,
        id INTEGER NOT NULL CHECK (id > 0),
        source_chat_id INTEGER NOT NULL,
        source_message_id INTEGER NOT NULL CHECK (source_message_id > 0),
        PRIMARY KEY (chat_id, id),
        UNIQUE (chat_id, source_chat_id, source_message_id)
      ) STRICT
    SQL
  end

  def restore_sources(sources)
    return import_existing_sources unless sources

    sources.each do |source|
      @db.execute('INSERT INTO family_record_sources VALUES (?, ?, ?, ?)', source.values_at(*SOURCE_COLUMNS))
    end
    missing = @db.get_first_value(<<~SQL)
      SELECT 1 FROM family_records LEFT JOIN family_record_sources USING (chat_id, id)
      WHERE source_message_id IS NULL LIMIT 1
    SQL
    raise ArgumentError, 'Missing source IDs for family records' if missing
  end

  def import_existing_sources
    @db.execute(<<~SQL)
      INSERT INTO family_record_sources (chat_id, id, source_chat_id, source_message_id)
      SELECT records.chat_id, records.id, records.chat_id, records.id
      FROM family_records AS records LEFT JOIN family_record_sources AS sources USING (chat_id, id)
      WHERE sources.id IS NULL
    SQL
  end
end
