# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeScheduledStatus do
  let(:account) { Fabricate(:account) }
  let(:future) { Time.now.utc + 2.hours }

  def capture_sql_labels(&block)
    capture_notifications('sql.qsql', &block).filter_map { |event| event.payload[:label] }
  end

  def draft(scheduled_at:, owner: nil)
    described_class::Draft.new(account_id: (owner || account).id, scheduled_at: scheduled_at, params: {})
  end

  def insert_rows(account, count, scheduled_at_sql)
    ApplicationRecord.connection.execute(<<~SQL.squish)
      INSERT INTO scheduled_statuses (account_id, params, scheduled_at)
      SELECT #{account.id}, '{}'::jsonb, #{scheduled_at_sql}
      FROM generate_series(1, #{count}) AS i
    SQL
  end

  describe 'schedule ownership' do
    it 'does not return another owner’s record or reserved uploads in the page' do
      other = Fabricate(:account)
      media = Fabricate(:media_attachment, account: other)
      row = create_scheduled_status(account: other, media: [media])

      expect(described_class.page(account.id, limit: 20, options: {})).to be_empty
      expect { described_class.find_owned!(account.id, row.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(media.reload.scheduled_status_id).to eq(row.id)
    end
  end

  describe 'validations' do
    it 'SS-FIX-07 rejects scheduled_at inside the minimum offset with the stock text', :aggregate_failures do
      record = draft(scheduled_at: 4.minutes.from_now)

      expect(record).to_not be_valid
      expect(record.errors[:scheduled_at]).to include(I18n.t('scheduled_statuses.too_soon'))
      expect { record.validate! }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Scheduled at date must be in the future')
    end

    it 'SS-FIX-07 accepts a value at least five minutes in the future' do
      expect(draft(scheduled_at: Time.now.utc + described_class::MINIMUM_OFFSET + 1.second)).to be_valid
    end

    it 'SS-FIX-08 keeps the exact total limit message' do
      insert_rows(account, described_class::TOTAL_LIMIT, "now() + interval '1 hour' + i * interval '1 day'")

      record = draft(scheduled_at: future)

      expect(record).to_not be_valid
      expect(record.errors[:base]).to include(I18n.t('scheduled_statuses.over_total_limit', count: described_class::TOTAL_LIMIT))
    end

    it 'SS-FIX-08 accepts one row below the total limit' do
      insert_rows(account, described_class::TOTAL_LIMIT - 1, "now() + interval '1 hour' + i * interval '1 day'")

      expect(draft(scheduled_at: future)).to be_valid
    end

    it 'SS-FIX-08 keeps the exact daily limit message for the scheduled date' do
      base_time = future.change(hour: 12)
      insert_rows(account, described_class::DAILY_LIMIT, "#{ApplicationRecord.connection.quote(base_time)}::timestamp + i * interval '1 minute'")

      record = draft(scheduled_at: base_time + 10.minutes)

      expect(record).to_not be_valid
      expect(record.errors[:base]).to include(I18n.t('scheduled_statuses.over_daily_limit', count: described_class::DAILY_LIMIT))
    end
  end

  describe '.find_owned! and .find!' do
    it 'SS-FIX-09 casts ids like the retired find statement', :aggregate_failures do
      row = create_scheduled_status(account: account)

      expect(described_class.find_owned!(account.id, row.id)).to have_attributes(id: row.id)
      expect(described_class.find_owned!(account.id, " #{row.id} ").id).to eq(row.id)
      expect(described_class.find_owned!(account.id, "+#{row.id}").id).to eq(row.id)
      expect(described_class.find_owned!(account.id, "#{row.id}.9").id).to eq(row.id)
      expect(described_class.find!(row.id.to_s).id).to eq(row.id)
    end

    it 'SS-FIX-04 hides missing, foreign and non-numeric ids as not found', :aggregate_failures do
      row = create_scheduled_status(account: account)
      foreign = Fabricate(:account)

      expect { described_class.find_owned!(account.id, 'abc') }.to raise_error(ActiveRecord::RecordNotFound)
      expect { described_class.find_owned!(account.id, '-1') }.to raise_error(ActiveRecord::RecordNotFound)
      expect { described_class.find_owned!(foreign.id, row.id) }.to raise_error(ActiveRecord::RecordNotFound)
      expect { described_class.find!(row.id + 1) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it 'SS-FIX-09 turns an out-of-range id into the stock not-found' do
      expect { described_class.find_owned!(account.id, '99999999999999999999') }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe '.page' do
    let!(:rows) do
      Array.new(25) { |i| create_scheduled_status(account: account, scheduled_at: future + i.minutes) }
    end

    it 'SS-FIX-01 returns the newest rows first' do
      expect(described_class.page(account.id, limit: 20, options: ActionController::Parameters.new).map(&:id))
        .to eq(rows.last(20).reverse.map(&:id))
    end

    it 'SS-FIX-02 caps by the controller limit, not the table' do
      expect(described_class.page(account.id, limit: 40, options: ActionController::Parameters.new).size).to eq(25)
      expect(described_class.page(account.id, limit: 0, options: ActionController::Parameters.new)).to eq([])
    end

    it 'SS-FIX-10 follows max_id, since_id and min_id like Paginable', :aggregate_failures do
      expect(described_class.page(account.id, limit: 20, options: ActionController::Parameters.new(max_id: rows[10].id.to_s)).map(&:id))
        .to eq(rows.first(10).reverse.map(&:id))
      expect(described_class.page(account.id, limit: 20, options: ActionController::Parameters.new(since_id: rows[19].id.to_s)).map(&:id))
        .to eq(rows.last(5).reverse.map(&:id))
      expect(described_class.page(account.id, limit: 20, options: ActionController::Parameters.new(min_id: rows[3].id.to_s)).map(&:id))
        .to eq(rows.drop(4).first(20).reverse.map(&:id))
      expect(described_class.page(account.id, limit: 20, options: ActionController::Parameters.new(min_id: rows[3].id.to_s, max_id: rows[20].id.to_s)).map(&:id))
        .to eq(rows[4..19].reverse.map(&:id))
    end

    it 'SS-FIX-10 treats non-numeric cursors as NULL, which matches nothing' do
      expect(described_class.page(account.id, limit: 20, options: ActionController::Parameters.new(max_id: 'abc'))).to eq([])
      expect(described_class.page(account.id, limit: 20, options: ActionController::Parameters.new(since_id: 'abc'))).to eq([])
    end

    it 'SS-FIX-10 raises the stock range error for an out-of-range cursor' do
      expect { described_class.page(account.id, limit: 20, options: ActionController::Parameters.new(max_id: '99999999999999999999')) }
        .to raise_error(ActiveModel::RangeError, /out of range/)
    end
  end

  describe '.create!' do
    it 'SS-WR-01 inserts one row and binds media with a timestamp update' do
      media = Fabricate(:media_attachment, account: account)
      other_media = Fabricate(:media_attachment, account: account)
      media.reload
      previous_updated_at = media.updated_at
      scheduled_at = future.change(usec: 123_456)

      status = described_class.create!(
        account_id: account.id,
        scheduled_at: scheduled_at,
        params: { text: 'hello', media_ids: [media.id.to_s], scheduled_at: nil },
        media_attachments: [media, other_media]
      )

      expect(status.id).to be_a(Integer)
      expect(status.scheduled_at.iso8601(6)).to eq(scheduled_at.iso8601(6))
      expect(status.params).to eq('text' => 'hello', 'media_ids' => [media.id.to_s], 'scheduled_at' => nil)
      expect(status.params.keys).to eq(%w(text media_ids scheduled_at))
      expect(status.media_attachments.map(&:id)).to eq([media.id, other_media.id])
      expect(scheduled_status_count(account)).to eq(1)
      expect(media.reload.scheduled_status_id).to eq(status.id)
      expect(other_media.reload.scheduled_status_id).to eq(status.id)
      expect(media.updated_at).to be > previous_updated_at
      expect(Status.kept_count_for_account(account.id)).to eq(0)
    end

    it 'SS-WR-02 rejects too soon without inserting a row' do
      expect do
        described_class.create!(account_id: account.id, scheduled_at: 4.minutes.from_now, params: { text: 'soon' })
      end.to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Scheduled at date must be in the future')

      expect(scheduled_status_count(account)).to eq(0)
    end

    it 'SS-FIX-07 preserves microsecond precision from the input' do
      status = described_class.create!(account_id: account.id, scheduled_at: future.change(usec: 654_321), params: {})

      expect(status.scheduled_at.usec).to eq(654_321)
      expect(scheduled_status_row(status.id).scheduled_at.usec).to eq(654_321)
    end
  end

  describe '.update!' do
    it 'SS-WR-04 updates a changed scheduled_at' do
      row = create_scheduled_status(account: account, scheduled_at: future)
      new_time = future + 90.minutes

      updated = described_class.update!(row, { scheduled_at: new_time.iso8601(6) })

      expect(updated.scheduled_at.to_i).to eq(new_time.to_i)
      expect(scheduled_status_row(row.id).scheduled_at.to_i).to eq(new_time.to_i)
    end

    it 'SS-WR-04 issues no write for an unchanged or absent value', :aggregate_failures do
      row = create_scheduled_status(account: account, scheduled_at: future)

      unchanged = capture_sql_labels { described_class.update!(row, { scheduled_at: row.scheduled_at.iso8601(6) }) }
      absent = capture_sql_labels { described_class.update!(row, {}) }

      expect(unchanged).to eq(['NativeScheduledStatusQueries::LimitCounts'])
      expect(absent).to eq(['NativeScheduledStatusQueries::LimitCounts'])
      expect(scheduled_status_row(row.id).scheduled_at.to_i).to eq(row.scheduled_at.to_i)
    end

    it 'cannot update a schedule after the publisher claims it' do
      record = create_scheduled_status(account: account, scheduled_at: future)
      expect(described_class.take_for_publication!(record.id).id).to eq(record.id)

      expect { described_class.update!(record, scheduled_at: future + 1.hour) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(scheduled_status_row(record.id)).to be_nil
    end

    it 'SS-WR-04 rejects a too-soon value and keeps the stored row' do
      row = create_scheduled_status(account: account, scheduled_at: future)

      expect { described_class.update!(row, { scheduled_at: 4.minutes.from_now.iso8601 }) }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Scheduled at date must be in the future')

      expect(scheduled_status_row(row.id).scheduled_at.to_i).to eq(row.scheduled_at.to_i)
    end

    it 'SS-WR-04 coerces an invalid date to NULL like the model attribute' do
      row = create_scheduled_status(account: account, scheduled_at: future)

      updated = described_class.update!(row, { scheduled_at: 'not-a-date' })

      expect(updated.scheduled_at).to be_nil
      expect(scheduled_status_row(row.id).scheduled_at).to be_nil
    end

    it 'SS-FIX-08 applies the daily limit to an unchanged update too' do
      base_time = future.change(hour: 12)
      rows = Array.new(described_class::DAILY_LIMIT) do |i|
        create_scheduled_status(account: account, scheduled_at: base_time + i.minutes)
      end

      expect { described_class.update!(rows.first, {}) }
        .to raise_error(ActiveRecord::RecordInvalid, /You have exceeded the limit of 25 scheduled posts for today/)
    end
  end

  describe '.destroy!' do
    it 'SS-WR-05 unlinks media without touching updated_at, then deletes the row', :aggregate_failures do
      media = Fabricate(:media_attachment, account: account)
      row = create_scheduled_status(account: account, media: [media])
      media.reload
      previous_updated_at = media.updated_at

      expect(capture_sql_labels { described_class.destroy!(row) }).to eq(['NativeScheduledStatusQueries::Delete'])

      expect(scheduled_status_row(row.id)).to be_nil
      expect(media.reload.scheduled_status_id).to be_nil
      expect(media.updated_at).to eq(previous_updated_at)
    end
  end

  context 'when cancelling on the standalone writer', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'rolls the schedule and both upload reservations back together', :aggregate_failures do
      media = Fabricate.times(2, :media_attachment, account:)
      row = create_scheduled_status(account:, media:)

      with_standalone_writer do |source|
        source.transaction do |db|
          described_class.destroy!(row)
          expect(MediaAttachmentQueries::ForScheduledStatus.call(db, id: row.id)).to be_empty
          expect { described_class.find!(row.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
          raise Mastodon::Persistence::Rollback
        end

        expect(described_class.find_owned!(account.id, row.id).media_attachments.map(&:id)).to match_array(media.map(&:id))
      end
    end
  end

  describe 'stale ownership' do
    it 'cannot update, unlink uploads, or delete across the original owner boundary', :aggregate_failures do
      replacement = Fabricate(:account)
      media = Fabricate(:media_attachment, account: account)
      stale = create_scheduled_status(account: account, media: [media], scheduled_at: future)
      ApplicationRecord.with_connection do |connection|
        connection.raw_connection.exec_params('UPDATE scheduled_statuses SET account_id = $1 WHERE id = $2', [replacement.id, stale.id])
      end

      expect { described_class.update!(stale, scheduled_at: future + 1.hour) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { described_class.destroy!(stale) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.find_owned!(replacement.id, stale.id)).to have_attributes(scheduled_at: be_within(0.001).of(future))
      expect(media.reload.scheduled_status_id).to eq(stale.id)
    end
  end

  describe '.delete_all_for_account' do
    it 'SS-WR-07 deletes only the owned rows, in batches' do
      foreign = Fabricate(:account)
      stub_const('NativeScheduledStatus::BATCH_SIZE', 2)
      3.times { create_scheduled_status(account: account) }
      create_scheduled_status(account: foreign)

      described_class.delete_all_for_account(account.id)

      expect(scheduled_status_count(account)).to eq(0)
      expect(scheduled_status_count(foreign)).to eq(1)
    end
  end

  describe '.each_due' do
    it 'SS-JOB-01 yields only rows inside the lookahead, in primary-key order' do
      now = Time.now.utc
      due1 = create_scheduled_status(account: account, scheduled_at: now - 1.minute)
      due2 = create_scheduled_status(account: account, scheduled_at: now)
      null_at = create_scheduled_status(account: account, scheduled_at: nil)
      future = create_scheduled_status(account: account, scheduled_at: now + described_class::MINIMUM_OFFSET + 2.seconds)

      yielded = []
      described_class.each_due(now + described_class::MINIMUM_OFFSET) { |row| yielded << row.id }

      expect(yielded).to eq([due1.id, due2.id])
      expect(yielded).to_not include(null_at.id, future.id)
    end

    it 'SS-JOB-02 keeps paging past the batch size' do
      stub_const('NativeScheduledStatus::BATCH_SIZE', 2)
      now = Time.now.utc
      ids = Array.new(3) { create_scheduled_status(account: account, scheduled_at: now + 1.minute).id }

      yielded = []
      described_class.each_due(now + described_class::MINIMUM_OFFSET) { |row| yielded << row.id }

      expect(yielded).to eq(ids)
    end
  end

  describe '.unsaved' do
    it 'SS-WR-03 returns a serializer-compatible object with no id and no row' do
      media = Fabricate(:media_attachment, account: account)

      status = described_class.unsaved(account_id: account.id, scheduled_at: future, params: { text: 'dropped' }, media_attachments: [media])

      expect(status.id).to be_nil
      expect(status).to_not be_persisted
      expect(status.params).to eq('text' => 'dropped')
      expect(status.media_attachments).to eq([media])
      expect(scheduled_status_count(account)).to eq(0)
    end

    it 'SS-WR-03 clears only the in-memory association of media bound to another schedule', :aggregate_failures do
      other_row = create_scheduled_status(account: account)
      media = Fabricate(:media_attachment, account: account, scheduled_status_id: other_row.id)

      described_class.unsaved(account_id: account.id, scheduled_at: future, params: {}, media_attachments: [media])

      expect(media.scheduled_status_id).to be_nil
      expect(media.reload.scheduled_status_id).to eq(other_row.id)
    end
  end
end
