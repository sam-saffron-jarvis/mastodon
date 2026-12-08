# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FilterCache do
  let(:account) { Fabricate(:account) }
  let(:repository) { FilterRepository.new(account) }
  let(:filter) { Fabricate(:custom_filter, account:, expires_at: 1.minute.from_now) }

  before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

  describe '.keyword_regex' do
    it 'places boundaries on word characters only and escapes metacharacters' do
      expect(described_class.keyword_regex('test', true)).to eq(/(?mix:\btest\b)/)
      expect(described_class.keyword_regex('test#', true)).to eq(/(?mix:\btest\#)/)
      expect(described_class.keyword_regex('#test', true)).to eq(/(?mix:\#test\b)/)
      expect(described_class.keyword_regex('t.st', false)).to eq(/t\.st/i)
    end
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
