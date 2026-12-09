# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AnnouncementMutes do
  let(:account) { Fabricate(:account) }
  let(:announcement) { Fabricate(:announcement) }

  def timestamps(id)
    ActiveRecord::Base.connection.select_one(
      "SELECT created_at, updated_at FROM announcement_mutes WHERE id = #{id}"
    )
  end

  describe '.dismiss!' do
    it 'inserts one row and returns its id' do
      id = described_class.dismiss!(account_id: account.id, announcement_id: announcement.id)

      expect(id).to be_a(Integer)
      expect(timestamps(id)['created_at']).to be_present
      expect(timestamps(id)['updated_at']).to be_present
    end

    it 'keeps Rails microsecond precision when the clock would round to the next second' do
      account_id = account.id
      announcement_id = announcement.id
      now = Time.utc(2026, 1, 8, 12, 1, 2) + Rational(999_999_789, 1_000_000_000)
      allow(Time).to receive(:now).and_return(now)

      id = described_class.dismiss!(account_id:, announcement_id:)

      expect(timestamps(id).values).to eq([now.floor(6), now.floor(6)])
    end

    it 'returns the existing id without touching the row' do
      id = described_class.dismiss!(account_id: account.id, announcement_id: announcement.id)
      first = timestamps(id)

      travel 1.hour do
        expect(described_class.dismiss!(account_id: account.id, announcement_id: announcement.id)).to eq(id)
      end

      expect(timestamps(id)).to eq(first)
    end

    it 'keeps the unique constraint on the table' do
      described_class.dismiss!(account_id: account.id, announcement_id: announcement.id)

      expect do
        AnnouncementMuteQueries.db do |db|
          AnnouncementMuteQueries::Insert.call(db, account_id: account.id, announcement_id: announcement.id, now: Time.now.utc)
        end
      end.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'keeps the retired uniqueness validation text' do
      expect do
        described_class.raise_taken!(account_id: account.id, announcement_id: announcement.id)
      end.to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Account has already been taken')
    end
  end

  describe '.muted?' do
    it 'is scoped to the account and announcement pair', :aggregate_failures do
      expect(described_class.muted?(account_id: account.id, announcement_id: announcement.id)).to be(false)

      Fabricate(:announcement_mute, account: account, announcement: announcement)

      expect(described_class.muted?(account_id: account.id, announcement_id: announcement.id)).to be(true)
      expect(described_class.muted?(account_id: Fabricate(:account).id, announcement_id: announcement.id)).to be(false)
      expect(described_class.muted?(account_id: account.id, announcement_id: Fabricate(:announcement).id)).to be(false)
    end

    it 'is false without a viewer' do
      Fabricate(:announcement_mute, account: account, announcement: announcement)

      expect(described_class.muted?(account_id: nil, announcement_id: announcement.id)).to be(false)
      expect(described_class.muted?(account_id: account.id, announcement_id: nil)).to be(false)
    end
  end

  describe 'dependent destroys' do
    it 'deletes the rows for an account' do
      Fabricate(:announcement_mute, account: account, announcement: announcement)

      expect(described_class.delete_for_account(account.id)).to eq(1)
      expect(described_class.muted?(account_id: account.id, announcement_id: announcement.id)).to be(false)
    end

    it 'deletes the rows for an announcement' do
      Fabricate(:announcement_mute, account: account, announcement: announcement)

      expect(described_class.delete_for_announcement(announcement.id)).to eq(1)
      expect(described_class.muted?(account_id: account.id, announcement_id: announcement.id)).to be(false)
    end

    # The retired `has_many ..., dependent: :destroy` ran in association order:
    # announcement mutes, then announcement reactions, then the announcement row.
    it 'keeps the mute delete ahead of the reactions and the announcement row' do
      Fabricate(:announcement_mute, account: account, announcement: announcement)
      Fabricate(:announcement_reaction, account: account, announcement: announcement, name: '😀')
      Fabricate(:announcement_reaction, account: account, announcement: announcement, name: '❤️')
      statements = []

      listener = Qsql.subscribe do |event|
        case event.label.to_s
        when 'AnnouncementMuteQueries::DeleteForAnnouncement' then statements << :mutes
        when 'AnnouncementReactionQueries::IdsForAnnouncement' then statements << :reaction_scan
        when 'AnnouncementReactionQueries::Delete' then statements << :reaction_delete
        end
      end
      counter = lambda do |_name, _start, _finish, _id, payload|
        statements << :announcements if payload[:sql].to_s.start_with?('DELETE FROM "announcements"')
      end

      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { announcement.destroy! }

      expect(statements).to eq(%i(mutes reaction_scan reaction_delete reaction_delete announcements))
    ensure
      Qsql.unsubscribe(listener) if listener
    end
  end

  describe 'retirement' do
    it 'removes the class and both associations', :aggregate_failures do
      expect(defined?(AnnouncementMute)).to be_nil
      expect(Account.new).to_not respond_to(:announcement_mutes)
      expect(Announcement.new).to_not respond_to(:announcement_mutes)
    end
  end
end
