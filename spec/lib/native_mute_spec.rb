# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeMute do
  let(:account) { Fabricate(:account) }
  let(:target_account) { Fabricate(:account) }

  describe '.mute!' do
    it 'creates the row with stock defaults and returns its reader' do
      mute = account.mute!(target_account)

      expect(mute).to be_a described_class::Mute
      expect(mute.id).to be_present
      expect(mute.account_id).to eq(account.id)
      expect(mute.target_account_id).to eq(target_account.id)
      expect(mute.hide_notifications?).to be true
      expect(mute.expires_at).to be_nil
      expect(mute.expires?).to be false
      expect(mute.expired?).to be false
    end

    it 'stores notifications: false without hiding them' do
      mute = account.mute!(target_account, notifications: false)

      expect(mute.hide_notifications?).to be false
      expect(hide_notifications_for(account, target_account)).to be false
    end

    it 'keeps one row per pair and refreshes the expiry' do
      account.mute!(target_account)
      first = mute_row(account, target_account)

      travel_to(1.minute.from_now) do
        account.mute!(target_account, duration: 300)

        expect(mute_count(account)).to eq 1
        row = mute_row(account, target_account)
        expect(row.id).to eq first.id
        expect(row.expires_at).to be_within(1.second).of(5.minutes.from_now)
        expect(row.hide_notifications?).to be true
      end
    end

    it 'clears a stored expiry when the duration is zero' do
      account.mute!(target_account, duration: 300)
      account.mute!(target_account)

      row = mute_row(account, target_account)
      expect(row.expires_at).to be_nil
      expect(mute_count(account)).to eq 1
    end

    it 'toggles hide_notifications on an existing row only when it differs' do
      account.mute!(target_account, notifications: true)

      expect { account.mute!(target_account, notifications: true) }
        .to_not change { hide_notifications_for(account, target_account) }.from(true)
      expect { account.mute!(target_account, notifications: false) }
        .to change { hide_notifications_for(account, target_account) }.from(true).to(false)
    end

    it 'does not create a row for a self-mute' do
      expect { MuteService.new.call(account, account) }.to_not(change { mute_count(account) })
    end

    it 'stores the same truncated times as Rails for create, refresh and notification changes' do
      account
      target_account
      clock = Time.utc(2026, 1, 8, 12, 1, 2) + Rational(999_999_789, 1_000_000_000)
      allow(Time).to receive(:now).and_return(clock)
      account.mute!(target_account, duration: 300)

      expect(mute_row(account, target_account)).to have_attributes(
        created_at: clock.floor(6), updated_at: clock.floor(6), expires_at: (clock + 300).floor(6)
      )

      later = clock + 5
      allow(Time).to receive(:now).and_return(later)
      account.mute!(target_account, notifications: false, duration: 300)

      expect(mute_row(account, target_account)).to have_attributes(
        created_at: clock.floor(6), updated_at: later.floor(6), expires_at: (later + 300).floor(6), hide_notifications: false
      )
    end

    it 'validates a duplicate that becomes visible after the initial lookup' do
      existing = account.mute!(target_account)
      allow(MuteQueries::Find).to receive(:call).and_return(nil)

      expect { account.mute!(target_account) }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Account has already been taken')
      expect(mute_count(account)).to eq(1)
      expect(described_class.find(existing.id).hide_notifications?).to be(true)
    end

    it 'leaves no row and no committed cache work when the caller rolls back', :aggregate_failures do
      expect do
        ApplicationRecord.transaction do
          account.mute!(target_account)
          raise ActiveRecord::Rollback
        end
      end.to_not(change { mute_count(account) })
    end
  end

  describe '.create!' do
    it 'rejects an existing pair with the stock validation error', :aggregate_failures do
      mute = described_class.create!(account:, target_account:)

      expect { described_class.create!(account:, target_account:, hide_notifications: false) }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Account has already been taken') { |error|
          expect(error.record.errors.details).to eq(account_id: [{ error: :taken, value: account.id }])
          expect(error.record.id).to be_nil
        }
      expect(mute_count(account)).to eq(1)
      expect(mute_row(account, target_account).id).to eq(mute.id)
      expect(hide_notifications_for(account, target_account)).to be true
    end
  end

  describe '.unmute!' do
    it 'deletes the owned pair in one statement without affecting another viewer', :aggregate_failures do
      mine = account.mute!(target_account)
      other = Fabricate(:account).mute!(target_account)
      result = nil
      labels = capture_notifications('sql.qsql') do
        result = account.unmute!(target_account)
      end.map { |event| event.payload[:label] }

      expect(labels.grep(/\AMuteQueries::/)).to eq(['MuteQueries::Delete'])
      expect(result).to have_attributes(id: mine.id, destroyed?: true)
      expect(described_class.find(other.id)).to be_present
    end

    it 'deletes the row and returns the destroyed reader' do
      account.mute!(target_account)
      returned = nil

      expect { returned = account.unmute!(target_account) }
        .to change { mute_count(account) }.from(1).to(0)
      expect(returned).to be_a described_class::Mute
      expect(returned).to be_destroyed
    end

    it 'returns nil when there is no row' do
      expect(account.unmute!(target_account)).to be_nil
    end
  end

  describe '.muting? and .muting_notifications?' do
    it 'reflects the row and its hide_notifications flag' do
      expect(account.muting?(target_account)).to be false
      expect(account.muting_notifications?(target_account)).to be false

      account.mute!(target_account, notifications: false)

      expect(account.muting?(target_account)).to be true
      expect(account.muting_notifications?(target_account)).to be false

      account.mute!(target_account, notifications: true)

      expect(account.muting_notifications?(target_account)).to be true
      expect(account.muting?(target_account.id)).to be true
    end

    it 'has no row for another viewer' do
      account.mute!(target_account)

      expect(Account.find_by(id: Fabricate(:account).id).muting?(target_account)).to be false
    end
  end

  describe 'muting in preloaded account policies' do
    it 'returns the presenter shape including expired rows' do
      account.mute!(target_account, notifications: false, duration: 300)
      expired = Fabricate(:account)
      account.mute!(expired, duration: -5)

      map = account.relations_map([target_account.id, expired.id, 0]).fetch(:muting)

      expect(map.keys).to contain_exactly(target_account.id, expired.id)
      expect(map[target_account.id][:notifications]).to be false
      expect(map[target_account.id][:expires_at]).to be_within(1.second).of(5.minutes.from_now)
      expect(map[expired.id][:notifications]).to be true
      expect(map[expired.id][:expires_at]).to be_within(1.second).of(5.seconds.ago)
    end

    it 'is empty for an account without mutes' do
      expect(account.relations_map([target_account.id]).fetch(:muting)).to eq({})
    end

    it 'binds live records and ignores entries that cannot match' do
      account.mute!(target_account, notifications: false)

      map = account.relations_map([target_account, nil, 'not-an-id']).fetch(:muting)

      expect(map.keys).to contain_exactly(target_account.id)
      expect(map[target_account.id][:notifications]).to be false
    end
  end

  describe '.muting_any? and .notifying_any?' do
    it 'answers for id lists and distinguishes hidden notifications' do
      account.mute!(target_account)

      expect(described_class.muting_any?(account.id, [target_account.id, 0])).to be true
      expect(described_class.notifying_any?(account.id, [target_account.id, 0])).to be true

      account.mute!(target_account, notifications: false)

      expect(described_class.muting_any?(account.id, [target_account.id])).to be true
      expect(described_class.notifying_any?(account.id, [target_account.id])).to be false
    end

    it 'binds account records, a lone record and a lone id like the stock foreign key' do
      account.mute!(target_account)

      expect(described_class.muting_any?(account.id, [target_account])).to be true
      expect(described_class.notifying_any?(account.id, [target_account])).to be true
      expect(described_class.muting_any?(account.id, target_account)).to be true
      expect(described_class.notifying_any?(account.id, target_account.id)).to be true
    end

    it 'matches nothing for no candidates and for another account mute' do
      account.mute!(target_account)

      expect(described_class.muting_any?(account.id, [])).to be false
      expect(described_class.notifying_any?(account.id, [])).to be false
      expect(described_class.muting_any?(account.id, nil)).to be false
      expect(described_class.notifying_any?(account.id, nil)).to be false
      expect(described_class.muting_any?(account.id, [nil])).to be false
      expect(described_class.muting_any?(account.id, [0, 'not-an-id'])).to be false
      expect(described_class.notifying_any?(target_account.id, [account])).to be false
    end
  end

  describe '.crutch_ids' do
    it 'returns the muted subset for ids and live records' do
      account.mute!(target_account, notifications: false)

      expect(described_class.crutch_ids(account.id, [target_account.id, account.id])).to contain_exactly(target_account.id)
      expect(described_class.crutch_ids(account.id, [target_account])).to contain_exactly(target_account.id)
      expect(described_class.crutch_ids(account.id, [])).to eq([])
    end
  end

  # The exact production shape of the mention filter: it pushes
  # `status.in_reply_to_account`, a live record, into the candidate list.
  describe 'FeedManager mention filter' do
    let(:author) { Fabricate(:account) }
    let(:reply_to) { Fabricate(:account) }
    let(:mentioned) { Fabricate(:account) }

    let(:status) do
      Fabricate(:status, account: author, thread: Fabricate(:status, account: reply_to)).tap do |status|
        Fabricate(:mention, account:, status:)
        Fabricate(:mention, account: mentioned, status:)
      end
    end

    def filter
      FeedManager.instance.filter?(:mentions, status, account)
    end

    it 'passes a mention that replies to an unmuted account' do
      expect(status.in_reply_to_account).to be_a Account
      expect(filter).to be false
    end

    it 'filters a mention that replies to a muted account' do
      account.mute!(reply_to)

      expect(filter).to be true
    end

    it 'filters a mention of a muted account' do
      account.mute!(mentioned)

      expect(filter).to be true
    end

    it 'keeps a mention replying to a mute that shows notifications' do
      account.mute!(reply_to, notifications: false)

      expect(filter).to be false
    end

    it 'filters a mention that replies to a blocked account' do
      account.block!(reply_to)

      expect(filter).to be true
    end

    it 'ignores a mute owned by another account' do
      reply_to.mute!(account)

      expect(filter).to be false
    end
  end

  describe 'MuteService intents' do
    it 'enqueues the block worker and the scheduled delete for a hiding mute' do
      allow(BlockWorker).to receive(:perform_async)
      mute = nil

      expect { mute = MuteService.new.call(account, target_account, duration: 300) }
        .to change { DeleteMuteWorker.jobs.size }.by(1)

      expect(BlockWorker).to have_received(:perform_async).with(account.id, target_account.id)
      expect(DeleteMuteWorker.jobs.last['args']).to eq([mute.id])
      expect(DeleteMuteWorker.jobs.last['at']).to be_within(1.second).of(300.seconds.from_now.to_f)
      expect(mute.id).to eq mute_row(account, target_account).id
    end

    it 'enqueues the feed worker when notifications are not hidden' do
      allow(MuteWorker).to receive(:perform_async)
      allow(BlockWorker).to receive(:perform_async)

      MuteService.new.call(account, target_account, notifications: false)

      expect(MuteWorker).to have_received(:perform_async).with(account.id, target_account.id)
      expect(BlockWorker).to_not have_received(:perform_async)
    end
  end

  describe '.destroy_for_account' do
    it 'deletes both directions on account destroy' do
      other = Fabricate(:account)
      other.mute!(account)
      account.mute!(target_account)

      expect { account.destroy }.to change {
        [described_class.excluded_ids(other.id).size, described_class.excluded_ids(account.id).size]
      }.from([1, 1]).to([0, 0])
    end
  end

  describe 'account purge' do
    [1_000, 1_002].each do |count|
      it "purges #{count} rows in each direction by primary-key page, owner first", :aggregate_failures do
        ids = seed_purge_mutes(count)
        events = []
        listener = Qsql.subscribe { |event| events << [event.sql[/\b(?:SELECT|DELETE)\b/], event.rows] }

        described_class.purge_owner(account.id)
        expect(purge_mute_ids).to eq((ids[:target] + ids[:unrelated]).sort)

        described_class.purge_target(account.id)
        expect(purge_mute_ids).to eq(ids[:unrelated])

        page_events = [['SELECT', 1_000], ['DELETE', 1_000], ['SELECT', count - 1_000]]
        page_events << ['DELETE', count - 1_000] if count > 1_000
        expect(events).to eq(page_events * 2)
      ensure
        Qsql.unsubscribe(listener) if listener
      end
    end

    it 'does not sweep a mute that appears behind the cursor after the IDs were selected' do
      ids = seed_purge_mutes(1_002)
      late_id = ids[:owner].first + 1
      listener = Qsql.subscribe do |event|
        next unless event.sql.include?('SELECT id FROM mutes') && event.rows == 1_000

        ApplicationRecord.lease_connection.execute(<<~SQL.squish)
          INSERT INTO mutes (id, account_id, target_account_id, created_at, updated_at)
          VALUES (#{late_id}, #{account.id}, #{target_account.id}, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
        SQL
      end

      described_class.purge_owner(account.id)

      expect(purge_mute_ids).to eq(([late_id] + ids[:target] + ids[:unrelated]).sort)
    ensure
      Qsql.unsubscribe(listener) if listener
    end
  end

  def seed_purge_mutes(count)
    owner = account.id
    unrelated = target_account.id
    peers = ApplicationRecord.lease_connection.select_values(<<~SQL.squish)
      INSERT INTO accounts (username, domain, created_at, updated_at)
      SELECT 'purge' || peer, 'example.com', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM generate_series(1, #{Integer(count)}) AS peer
      RETURNING id
    SQL
    other_id = 1_500_000_003
    owner_rows = peers.each_with_index.map { |peer, index| [1_500_000_000 + (index * 8), owner, index == 999 ? owner : peer] }
    target_rows = peers.each_with_index.map { |peer, index| [1_500_100_000 + (index * 8), peer, owner] }
    values = (owner_rows + target_rows + [[other_id, peers.first, unrelated]]).map do |id, muter, target|
      "(#{id}, #{muter}, #{target}, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)"
    end
    ApplicationRecord.lease_connection.execute(<<~SQL.squish)
      INSERT INTO mutes (id, account_id, target_account_id, created_at, updated_at) VALUES #{values.join(', ')}
    SQL
    { owner: owner_rows.map(&:first), target: target_rows.map(&:first), unrelated: [other_id] }
  end

  def purge_mute_ids
    ApplicationRecord.lease_connection.select_values('SELECT id FROM mutes ORDER BY id')
  end

  describe '.reattribute' do
    let(:surviving_account) { Fabricate(:account) }
    let(:merged_account) { Fabricate(:account) }

    it 'moves rows and skips pairs that already exist' do
      muter = Fabricate(:account)
      muter.mute!(merged_account)
      surviving_account.mute!(muter)

      described_class.reattribute(:target_account_id, merged_account.id, surviving_account.id)

      expect(mute_row(muter, surviving_account)).to be_present
      expect(mute_row(muter, merged_account)).to be_nil
      expect(described_class.excluded_ids(muter.id)).to contain_exactly(surviving_account.id)
    end
  end
end
