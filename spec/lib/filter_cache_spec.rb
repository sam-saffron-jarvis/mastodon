# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FilterCache do
  let(:account) { Fabricate(:account) }
  let(:repository) { FilterRepository.new(account) }
  let(:filter) { Fabricate(:custom_filter, account:, expires_at: 1.minute.from_now) }

  before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

  describe '.keyword_regex' do
    it 'bounds both word-character ends of a whole-word rule' do
      expect(described_class.keyword_regex('test', true)).to eq(/(?mix:\btest\b)/)
    end

    it 'bounds only the start when a whole-word rule ends in punctuation' do
      expect(described_class.keyword_regex('test#', true)).to eq(/(?mix:\btest\#)/)
    end

    it 'bounds only the end when a whole-word rule starts with punctuation' do
      expect(described_class.keyword_regex('#test', true)).to eq(/(?mix:\#test\b)/)
    end

    it 'uses an unbounded case-insensitive literal for a substring rule' do
      expect(described_class.keyword_regex('t.st', false)).to eq(/t\.st/i)
    end
  end

  it 'keeps stock v3 Marshal field ordering from the physical projection', :aggregate_failures do
    wire_fields = %i(id account_id expires_at phrase context created_at updated_at action)
    values = [1, 2, nil, 'test', ['home'], nil, nil, 0]
    attributes = wire_fields.zip(values).to_h.merge(wire_created_at: '2026-01-02 00:00:00.123456',
                                                     wire_expires_at: nil, wire_updated_at: '2026-01-02 00:00:01.123456')
    cached = CustomFilter.new(attributes)
    expect(cached.send(:marshal_dump).first.keys).to eq(wire_fields.map(&:to_s))
    expect(Marshal.load(Marshal.dump(cached)).send(:marshal_dump)).to eq(cached.send(:marshal_dump))
  end

  it 'refuses an unrecognizable v3 payload through the Redis cache error contract' do
    cached = CustomFilter.allocate
    expect { cached.send(:marshal_load, [{ 'id' => 1 }, false]) }.to raise_error(ArgumentError)
  end

  it 'warms once, skips empty filters, and drops expired filters on a cache hit', :aggregate_failures do
    freeze_time do
      repository.create_keyword!(filter.id, keyword: 'needle')
      Fabricate(:custom_filter, account:)

      first = capture_notifications('sql.qsql') { expect(described_class.for_account(account.id).map { |row, _| row.id }).to eq([filter.id]) }
      expect(first.map { |event| event.payload[:label] }).to eq(['FilterCacheQueries::Rules'])
      travel 2.minutes
      hit = capture_notifications('sql.qsql') { expect(described_class.for_account(account.id)).to be_empty }
      expect(hit).to be_empty
    end
  end

  it 'excludes already expired filters on a cold load' do
    expired_filter = Fabricate(:custom_filter, account:, expires_at: 1.minute.ago)
    repository.create_keyword!(expired_filter.id, keyword: 'expired')
    repository.create_keyword!(filter.id, keyword: 'active')

    expect(described_class.for_account(account.id).map { |row, _| row.id }).to eq([filter.id])
  end

  it 'does not expose mutable cached filter data on a cold or local cache hit', :aggregate_failures do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::RedisCacheStore.new(**REDIS_CONFIGURATION.cache))
    repository.create_keyword!(filter.id, keyword: 'needle')
    status = Fabricate(:status)
    repository.create_status_rule!(filter.id, status_id: status.id)

    Rails.cache.with_local_cache do
      2.times do
        filters = described_class.for_account(account.id)
        cached, rules = filters.fetch(0)
        expect([filters, filters.fetch(0), cached, cached.title, cached.context]).to all(be_frozen)
        expect(cached.context).to all(be_frozen)
        expect([rules, rules.fetch(:keywords), rules.fetch(:status_ids)]).to all(be_frozen)
        expect(cached.expires_at).to eq(filter.expires_at)
        cached.expires_at.utc.localtime('+11:00')
        expect(cached.expires_at.utc).to be_utc
      end
    end
  end

  it 'reloads changed filters within the same Redis-backed local cache scope', :aggregate_failures do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::RedisCacheStore.new(**REDIS_CONFIGURATION.cache))
    rule = repository.create_keyword!(filter.id, keyword: 'before')
    status = Fabricate(:status, text: 'before and after')

    Rails.cache.with_local_cache do
      expect(described_class.apply(described_class.for_account(account.id), status).map(&:keyword_matches)).to eq([['before']])
      repository.update_keyword!(rule.id, keyword: 'after')
      expect(described_class.apply(described_class.for_account(account.id), status).map(&:keyword_matches)).to eq([['after']])
    end
  end

  it 'defers an unchanged update’s cache effects until the outer transaction commits', :aggregate_failures do
    rule = repository.create_keyword!(filter.id, keyword: 'before')
    described_class.for_account(account.id)
    allow(redis).to receive(:publish).and_call_original

    ApplicationRecord.transaction(requires_new: true) do
      repository.update_legacy!(rule.id, {}, { whole_word: true })
      repository.update!(filter.id, title: filter.title)
      repository.update_keyword!(rule.id, keyword: 'before')
      raise ActiveRecord::Rollback
    end

    expect(Rails.cache.exist?("filters:v3:#{account.id}")).to be true
    expect(redis).to_not have_received(:publish)
  end

  it 'invalidates the shared cache key and publishes to both streams only after successful writes', :aggregate_failures do
    rule = repository.create_keyword!(filter.id, keyword: 'before')
    described_class.for_account(account.id)
    allow(redis).to receive(:publish).and_call_original

    ApplicationRecord.transaction(requires_new: true) do
      repository.update_keyword!(rule.id, keyword: 'rolled back')
      raise ActiveRecord::Rollback
    end

    expect(repository.keyword(rule.id).keyword).to eq('before')
    expect(Rails.cache.exist?("filters:v3:#{account.id}")).to be true
    expect(redis).to_not have_received(:publish)

    repository.update_keyword!(rule.id, keyword: 'after')

    expect(Rails.cache.exist?("filters:v3:#{account.id}")).to be false
    ["timeline:#{account.id}", "timeline:system:#{account.id}"].each do |channel|
      expect(redis).to have_received(:publish).with(channel, { event: :filters_changed }.to_json).once
    end
  end
end
