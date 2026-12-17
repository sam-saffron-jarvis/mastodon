# frozen_string_literal: true

require 'rails_helper'

RSpec.describe TagFollows do
  let(:account) { Fabricate(:user).account }
  let(:tag) { Fabricate(:tag) }

  def follow_count(account_id = nil)
    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM tag_follows#{" WHERE account_id = #{account_id}" if account_id}"
    ).to_i
  end

  def sequence_value
    ActiveRecord::Base.connection.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('tag_follows', 'id'))").to_i
  end

  describe '.find_or_create!' do
    it 'inserts one row and returns the value record with its tag' do
      record = nil

      expect { record = described_class.find_or_create!(account:, tag:) }
        .to change { follow_count }.by(1)

      expect(record).to be_a(TagFollow)
      expect(record.id).to be_present
      expect(record.account_id).to eq(account.id)
      expect(record.tag_id).to eq(tag.id)
      expect(record.tag).to eq(tag)
      expect(record.account).to eq(account)
      expect(record.created_at).to be_within(5.seconds).of(Time.current)
    end

    it 'persists a not-yet-saved tag once, like the stock belongs_to autosave' do
      unsaved = Tag.new(name: 'brand-new', display_name: 'Brand new')

      record = described_class.find_or_create!(account:, tag: unsaved)

      expect(unsaved).to be_persisted
      expect(record.tag_id).to eq(unsaved.id)
      expect(Tag.matching_name('brand-new').size).to eq(1)
    end

    it 'is idempotent: no second insert, no sequence movement, no rate limit use' do
      first = described_class.find_or_create!(account:, tag:, rate_limit: true)
      before_sequence = sequence_value
      remaining = RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i

      second = described_class.find_or_create!(account:, tag:, rate_limit: true)

      expect(second.id).to eq(first.id)
      expect(follow_count).to eq(1)
      expect(sequence_value).to eq(before_sequence)
      expect(RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i).to eq(remaining)
    end

    it 'records the follows rate limit once per inserted row' do
      remaining = RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i

      described_class.find_or_create!(account:, tag:, rate_limit: true)

      expect(RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i)
        .to eq(remaining - 1)
    end

    it 'does not charge the limiter when rate limiting is not requested' do
      remaining = RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i

      described_class.find_or_create!(account:, tag:)

      expect(RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i)
        .to eq(remaining)
    end

    it 'does not charge the limiter for a remote account' do
      remote = Fabricate(:account, domain: 'example.com')
      remaining = RateLimiter.new(remote, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i

      described_class.find_or_create!(account: remote, tag:, rate_limit: true)

      expect(RateLimiter.new(remote, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i)
        .to eq(remaining)
    end

    it 'rejects an over-limit fresh follow without inserting, but still advances the sequence' do
      RateLimiter::FAMILIES[:follows][:limit].times { RateLimiter.new(account, family: :follows).record! }
      before_sequence = sequence_value

      expect { described_class.find_or_create!(account:, tag:, rate_limit: true) }
        .to raise_error(Mastodon::RateLimitExceededError)

      expect(follow_count).to eq(0)
      expect(sequence_value).to eq(before_sequence + 1)
      expect(RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i).to eq(0)
    end

    it 'compensates the recorded rate limit when the surrounding transaction rolls back' do
      before_remaining = RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i
      before_sequence = sequence_value

      ApplicationRecord.transaction do
        described_class.find_or_create!(account:, tag:, rate_limit: true)
        expect(RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i)
          .to eq(before_remaining - 1)
        raise ActiveRecord::Rollback
      end

      expect(follow_count).to eq(0)
      expect(sequence_value).to eq(before_sequence + 1)
      expect(RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i)
        .to eq(before_remaining)
    end

    it 'returns the existing row when the insert loses a concurrent race' do
      existing = described_class.find_or_create!(account:, tag:)
      # Simulate the other writer committing between our lookup and insert.
      allow(described_class).to receive(:existing_row).and_return(nil)

      record = described_class.find_or_create!(account:, tag:, rate_limit: true)

      expect(record.id).to eq(existing.id)
      expect(follow_count).to eq(1)
      expect(RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining').to_i)
        .to eq(RateLimiter::FAMILIES[:follows][:limit])
    end

    it 'raises the stock finder error when a unique collision has no matching follow' do
      described_class.find_or_create!(account:, tag:)
      allow(described_class).to receive(:existing_row).and_return(nil)
      allow(TagFollows::Queries::ByAccountAndTag.variant(:lock)).to receive(:call).and_return(nil)

      expect { described_class.find_or_create!(account:, tag:, rate_limit: true) }
        .to raise_error(ActiveRecord::RecordNotFound) { |error| expect(error.model).to eq('TagFollow') }
      expect(follow_count).to eq(1)
    end

    it 'keeps a single row and raises nothing when two writers race the same follow', :clean_committed_records, use_transactional_tests: false do
      tags = Array.new(4) { Fabricate(:tag) }
      racer = Fabricate(:user).account

      tags.each do |racing_tag|
        results = Array.new(2) do
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do
              described_class.find_or_create!(account: racer, tag: racing_tag)
            end
          end
        end.map(&:value)

        expect(results.map(&:id).uniq.size).to eq(1)
        expect(ActiveRecord::Base.connection.select_value(
          "SELECT count(*) FROM tag_follows WHERE account_id = #{racer.id} AND tag_id = #{racing_tag.id}"
        ).to_i).to eq(1)
      end
    end
  end

  describe '.delete_for' do
    it 'deletes only the given account and tag' do
      mine = described_class.find_or_create!(account:, tag:)
      other_account = Fabricate(:user).account
      other = described_class.find_or_create!(account: other_account, tag:)

      expect(described_class.delete_for(account, tag)).to eq(1)

      expect(described_class.exists?(account_id: account.id, tag_id: tag.id)).to be(false)
      expect(described_class.exists?(account_id: other_account.id, tag_id: tag.id)).to be(true)
      expect(described_class.find_by_account_and_tag(account_id: other_account.id, tag_id: tag.id).id).to eq(other.id)
      expect(described_class.find_by_account_and_tag(account_id: account.id, tag_id: tag.id)).to be_nil
      expect(mine).to be_a(TagFollow)
    end

    it 'is a no-op when the follow is already gone' do
      expect(described_class.delete_for(account, tag)).to eq(0)
    end
  end

  describe '.exists?' do
    it 'answers for the exact pair' do
      expect(described_class.exists?(account_id: account.id, tag_id: tag.id)).to be(false)

      described_class.find_or_create!(account:, tag:)

      expect(described_class.exists?(account_id: account.id, tag_id: tag.id)).to be(true)
      expect(described_class.exists?(account_id: Fabricate(:account).id, tag_id: tag.id)).to be(false)
    end
  end

  describe '.tag_ids_for' do
    it 'returns every followed tag id for the account' do
      tags = Array.new(3) { Fabricate(:tag) }
      tags.each { |t| described_class.find_or_create!(account:, tag: t) }
      described_class.find_or_create!(account: Fabricate(:user).account, tag: Fabricate(:tag))

      expect(described_class.tag_ids_for(account)).to match_array(tags.map(&:id))
      expect(described_class.tag_ids_for(Fabricate(:account))).to eq([])
    end
  end

  describe '.tag_ids_for_tags' do
    it 'returns only the followed subset of the given tags' do
      followed, not_followed = Array.new(2) { Fabricate(:tag) }
      described_class.find_or_create!(account:, tag: followed)

      expect(described_class.tag_ids_for_tags(account_id: account.id, tag_ids: [followed.id, not_followed.id]))
        .to eq([followed.id])
      expect(described_class.tag_ids_for_tags(account_id: account.id, tag_ids: [])).to eq([])
      expect(described_class.tag_ids_for_tags(account_id: Fabricate(:account).id, tag_ids: [followed.id])).to eq([])
    end
  end

  describe '.page_for' do
    let(:owner) { Fabricate(:user).account }
    let!(:follows) do
      Array.new(4) { Fabricate(:tag) }.map { |t| described_class.find_or_create!(account: owner, tag: t) }
    end

    def names(page)
      page.map { |follow| follow.tag.name }
    end

    before do
      described_class.find_or_create!(account: Fabricate(:user).account, tag: Fabricate(:tag))
    end

    it 'returns the newest follows first with their tags, for this account only' do
      page = described_class.page_for(owner, limit: 100)

      expect(page.map(&:id)).to eq(follows.map(&:id).reverse)
      expect(page.map(&:tag)).to all(be_a(Tag))
      expect(names(page)).to eq(follows.map { |f| f.tag.name }.reverse)
    end

    it 'honours limit' do
      expect(described_class.page_for(owner, limit: 2).map(&:id)).to eq(follows.map(&:id).last(2).reverse)
      expect(described_class.page_for(owner, limit: 0)).to eq([])
    end

    it 'paginates down from max_id and up from since_id' do
      newest, second, _, oldest = follows.map(&:id).reverse

      expect(described_class.page_for(owner, limit: 10, max_id: newest).map(&:id)).to eq([second, follows[1].id, oldest])
      expect(described_class.page_for(owner, limit: 10, since_id: oldest).map(&:id)).to eq([newest, second, follows[1].id])
      expect(described_class.page_for(owner, limit: 1, max_id: newest, since_id: oldest).map(&:id)).to eq([second])
    end

    it 'returns rows after min_id ascending and then reversed, with max_id as an upper bound' do
      newest, second, third, oldest = follows.map(&:id).reverse

      expect(described_class.page_for(owner, limit: 10, min_id: oldest).map(&:id)).to eq([newest, second, third])
      expect(described_class.page_for(owner, limit: 10, min_id: oldest, max_id: newest).map(&:id)).to eq([second, third])
      # since_id is ignored once min_id is present, as stock's min_id branch did
      expect(described_class.page_for(owner, limit: 10, min_id: oldest, since_id: newest).map(&:id))
        .to eq([newest, second, third])
      expect(described_class.page_for(owner, limit: 10, min_id: newest)).to eq([])
    end

    it 'treats blank cursors as absent and casts like the bigint column' do
      expect(described_class.page_for(owner, limit: 10, max_id: '', since_id: '', min_id: '').size).to eq(4)
      expect(described_class.page_for(owner, limit: 10, max_id: '0')).to eq([])
      expect(described_class.page_for(owner, limit: 10, max_id: 'abc')).to eq([])
      expect(described_class.page_for(owner, limit: 10, min_id: '0').size).to eq(4)
      expect(described_class.page_for(owner, limit: 10, min_id: ['1']).size).to eq(4)
    end

    it 'drops a follow whose tag is deleted' do
      tag = follows.first.tag

      tag.destroy
      expect(Tag.find_by(id: tag.id)).to be_nil

      page = described_class.page_for(owner, limit: 100)
      expect(page.size).to eq(3)
      expect(names(page)).to_not include(tag.name)
    end

    it 'returns an empty page for an account without follows' do
      expect(described_class.page_for(Fabricate(:account), limit: 100)).to eq([])
    end
  end

  describe '.each_local_distribution_batch' do
    let(:status) { Fabricate(:status) }
    let(:tag) { Fabricate(:tag) }
    let(:other_tag) { Fabricate(:tag) }

    def follow(account)
      ActiveRecord::Base.connection.execute(
        "INSERT INTO tag_follows (account_id, tag_id, created_at, updated_at) VALUES (#{account.id}, #{tag.id}, now(), now())"
      )
    end

    it 'yields recently signed-in accounts with a user, excluding inactive and userless ones' do
      active = Fabricate(:user)
      inactive = Fabricate(:user)
      inactive.update!(current_sign_in_at: 30.days.ago)
      no_user = Fabricate(:account, user: nil)

      [active.account, inactive.account, no_user].each { |a| follow(a) }

      batches = described_class.each_local_distribution_batch([tag.id]).to_a

      expect(batches.size).to eq(1)
      expect(batches.first.map(&:account_id)).to eq([active.account.id])
    end

    it 'batches in primary-key order with find_in_batches boundaries' do
      accounts = Array.new(5) { Fabricate(:user).account }
      accounts.each { |a| follow(a) }

      batches = described_class.each_local_distribution_batch([tag.id], batch_size: 2).to_a

      expect(batches.map(&:size)).to eq([2, 2, 1])
      expect(batches.flatten.map(&:account_id)).to eq(accounts.map(&:id))
      expect(batches.flatten.map(&:id)).to eq(batches.flatten.map(&:id).sort)
    end

    it 'only includes the requested tags' do
      account = Fabricate(:user).account
      incoming = described_class.find_or_create!(account:, tag: other_tag)

      expect(described_class.each_local_distribution_batch([tag.id]).to_a).to eq([])
      expect(described_class.each_local_distribution_batch([other_tag.id]).to_a.flatten.map(&:account_id)).to eq([account.id])
      expect(incoming).to be_a(TagFollow)
    end

    it 'yields nothing for an empty tag list' do
      follow(Fabricate(:user).account)

      expect(described_class.each_local_distribution_batch([]).to_a).to eq([])
    end
  end

  describe '.merge_to!' do
    it 'moves follows, skips tags the destination already follows and bumps updated_at' do
      from = Fabricate(:user).account
      into = Fabricate(:user).account
      shared, only_from = Array.new(2) { Fabricate(:tag) }
      kept = described_class.find_or_create!(account: into, tag: shared)
      moved = described_class.find_or_create!(account: from, tag: only_from)
      described_class.find_or_create!(account: from, tag: shared)
      shared_time = kept.updated_at

      described_class.merge_to!(from:, into:)

      expect(described_class.find_by_account_and_tag(account_id: into.id, tag_id: shared.id).id).to eq(kept.id)
      expect(described_class.find_by_account_and_tag(account_id: from.id, tag_id: shared.id)).to be_present
      expect(described_class.find_by_account_and_tag(account_id: into.id, tag_id: only_from.id).id).to eq(moved.id)
      expect(described_class.find_by_account_and_tag(account_id: from.id, tag_id: only_from.id)).to be_nil
      expect(described_class.find_by_account_and_tag(account_id: into.id, tag_id: shared.id).updated_at).to eq(shared_time)
    end
  end

  describe '.destroy_for_account' do
    it 'deletes only that account’s follows' do
      other = Fabricate(:user).account
      Array.new(2) { Fabricate(:tag) }.each { |t| described_class.find_or_create!(account:, tag: t) }
      described_class.find_or_create!(account: other, tag: Fabricate(:tag))

      expect(described_class.destroy_for_account(account)).to eq(2)

      expect(described_class.tag_ids_for(account)).to eq([])
      expect(described_class.tag_ids_for(other).size).to eq(1)
    end
  end

  context 'on the standalone writer', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'keeps the caller transaction usable after a duplicate and moves later follows' do
      from = Fabricate(:account)
      into = Fabricate(:account)
      shared, moved = Array.new(2) { Fabricate(:tag) }

      with_standalone_writer do |source|
        source.transaction do
          kept = described_class.find_or_create!(account: into, tag: shared)
          described_class.find_or_create!(account: from, tag: shared)
          described_class.find_or_create!(account: from, tag: moved)
          described_class.merge_to!(from:, into:)
          expect(described_class.tag_ids_for(into)).to contain_exactly(shared.id, moved.id)
          expect(described_class.destroy_for_account(from)).to eq(1)
          expect(described_class.delete_for(into, moved)).to eq(1)
          allow(described_class).to receive(:existing_row).and_return(nil)
          expect(described_class.find_or_create!(account: into, tag: shared).id).to eq(kept.id)
        end
      end
      expect(described_class.tag_ids_for(into)).to eq([shared.id])
      expect(described_class.tag_ids_for(from)).to be_empty
    end
  end
end
