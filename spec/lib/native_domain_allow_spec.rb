# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeDomainAllow do
  include Redisable

  def insert_raw(domain, moderation_subscription_id = nil)
    now = Time.current.floor(6)
    ActiveRecord::Base.connection.select_value(
      ActiveRecord::Base.sanitize_sql_array(
        [
          'INSERT INTO domain_allows (domain, moderation_subscription_id, created_at, updated_at) ' \
          'VALUES (?, ?, ?, ?) RETURNING id',
          domain, moderation_subscription_id, now, now
        ]
      )
    )
  end

  describe 'validation' do
    it 'normalizes the domain with the same TagManager contract as the retired model' do
      candidate = described_class.create!(domain: '  HOST.example/  ')

      expect(candidate.domain).to eq 'host.example'
      expect(described_class.allowed_domains).to contain_exactly('host.example')
    end

    it 'requires a domain' do
      expect { described_class.create!({}) }
        .to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Domain can't be blank")
    end

    it 'rejects a non-normalized duplicate with the stock uniqueness message' do
      described_class.create!(domain: 'にゃん')

      expect { described_class.create!(domain: 'xn--r9j5b5b') }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Domain has already been taken')
    end

    it 'reports the same two errors as the retired model for a host Addressable rejects' do
      expect { described_class.create!(domain: 'foo bar') }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Domain is invalid, Domain is invalid')
    end

    it 'keeps the raw value and reports one error when the host is too long' do
      candidate = described_class::Candidate.new(domain: "#{'a' * 300}.example")

      expect(candidate).to_not be_valid
      expect(candidate.errors.full_messages).to eq ['Domain is invalid']
    end

    it 'accepts the candidate through the admin form object naming' do
      candidate = described_class::Candidate.new(domain: 'form.example')

      expect(candidate.model_name.param_key).to eq 'domain_allow'
      expect(candidate).to_not be_persisted
      expect(candidate.save).to be true
      expect(candidate).to be_persisted
      expect(candidate.id).to be_present
      expect(candidate.created_at).to be_present
    end
  end

  describe '.rule_for / .allowed?' do
    subject { described_class.rule_for(domain) }

    let(:domain) { 'host.example' }

    it 'returns nil without rows, and nil for blank input without a statement' do
      expect(subject).to be_nil
      expect(described_class.rule_for(nil)).to be_nil
      expect(described_class.rule_for('')).to be_nil
    end

    context 'with a matching row' do
      let!(:domain_allow) { described_class.create!(domain:) }

      it { is_expected.to be_a(described_class::Record).and(have_attributes(domain: 'host.example')) }

      it 'matches a non-normalized lookup value like the retired model' do
        expect(described_class.rule_for('  HOST.example/  ')).to have_attributes(id: domain_allow.id, domain: 'host.example')
        expect(described_class.allowed?('host.example')).to be true
      end
    end

    it 'propagates Addressable errors exactly like the retired model' do
      expect { described_class.rule_for('not a domain') }
        .to raise_error(Addressable::URI::InvalidURIError)
    end
  end

  describe '.allowed_domains' do
    it 'returns the domains in physical order' do
      expect(described_class.allowed_domains).to eq []

      described_class.create!(domain: 'good.domain')
      described_class.create!(domain: 'better.domain')

      expect(described_class.allowed_domains).to eq %w(good.domain better.domain)
    end
  end

  describe '.find' do
    it 'casts ids like the retired column type' do
      record = described_class.create!(domain: 'find.example')

      expect(described_class.find(record.id)).to have_attributes(id: record.id, domain: 'find.example')
      expect(described_class.find("#{record.id}abc").id).to eq record.id
      expect { described_class.find('abc') }
        .to raise_error(ActiveRecord::RecordNotFound, "Couldn't find DomainAllow with 'id'=\"abc\"")
      expect { described_class.find('99999999999999999999') }
        .to raise_error(ActiveRecord::RecordNotFound, "Couldn't find DomainAllow with 'id'=\"99999999999999999999\"")
    end
  end

  describe '.page' do
    it 'applies the stock descending and forward cursor shapes' do
      first = described_class.create!(domain: 'a.example')
      second = described_class.create!(domain: 'b.example')
      third = described_class.create!(domain: 'c.example')
      options = ActionController::Parameters.new

      expect(described_class.page(10, options).map(&:id)).to eq [third.id, second.id, first.id]
      expect(described_class.page(2, options).map(&:id)).to eq [third.id, second.id]
      expect(described_class.page(10, options.merge(max_id: second.id.to_s)).map(&:id)).to eq [first.id]
      expect(described_class.page(10, options.merge(since_id: first.id.to_s)).map(&:id)).to eq [third.id, second.id]
      expect(described_class.page(10, options.merge(min_id: first.id.to_s)).map(&:id)).to eq [third.id, second.id]
      expect(described_class.page(10, options.merge(min_id: first.id.to_s, max_id: third.id.to_s)).map(&:id)).to eq [second.id]
      expect(described_class.page(10, options.merge(max_id: '')).map(&:id)).to eq [third.id, second.id, first.id]
      expect(described_class.page(10, options.merge(max_id: 'abc'))).to eq []
      expect(described_class.page(0, options)).to eq []
      expect { described_class.page(10, options.merge(max_id: '99999999999999999999')) }
        .to raise_error(ActiveModel::RangeError)
    end
  end

  describe '.each_managed' do
    it 'yields the rows a subscription manages in primary-key order, excluding kept domains' do
      subscription_id = Fabricate(:moderation_subscription).id
      kept = described_class.create!(domain: 'kept.example', moderation_subscription_id: subscription_id)
      first = described_class.create!(domain: 'first.example', moderation_subscription_id: subscription_id)
      other = described_class.create!(domain: 'other-subscription.example', moderation_subscription_id: Fabricate(:moderation_subscription).id)
      second = described_class.create!(domain: 'second.example', moderation_subscription_id: subscription_id)

      seen = []
      described_class.each_managed(subscription_id, ['kept.example']) { |row| seen << row.id }

      expect(seen).to eq [first.id, second.id]
      expect(seen).to_not include kept.id, other.id
    end

    it 'pays no extra keyset predicate for the first batch and pages after 1000 rows' do
      subscription_id = Fabricate(:moderation_subscription).id
      # Raw inserts keep the 1001 rows from each running the create callbacks.
      ids = Array.new(1001) do |index|
        insert_raw("batch#{index}.example", subscription_id)
      end

      seen = []
      described_class.each_managed(subscription_id, []) { |row| seen << row.id }

      expect(seen).to eq ids
    end
  end

  describe '.domains_matching' do
    it 'returns only the requested domains in physical order' do
      described_class.create!(domain: 'one.example')
      described_class.create!(domain: 'two.example')
      described_class.create!(domain: 'three.example')

      expect(described_class.domains_matching(%w(three.example one.example))).to eq %w(one.example three.example)
      expect(described_class.domains_matching([])).to eq []
    end
  end

  describe 'materialisation effects' do
    def redis_keys
      with_redis { |redis| redis.keys('unique_subdomains_for:probe*').sort }
    end

    def cleanup_keys
      with_redis { |redis| redis.del(*redis_keys) if redis_keys.any? }
    end

    after { cleanup_keys }

    it 'refreshes the instances view and records the unique subdomain after commit' do
      expect(Instance.exists?(domain: 'probe-materialise.example')).to be false

      described_class.create!(domain: 'probe-materialise.example')

      expect(Instance.exists?(domain: 'probe-materialise.example')).to be true
      with_redis do |redis|
        expect(redis.pfcount('unique_subdomains_for:probe-materialise.example')).to eq 1
        expect(redis.ttl('unique_subdomains_for:probe-materialise.example')).to be_positive
      end
    end

    it 'skips both effects when the instance already exists' do
      Fabricate(:account, domain: 'probe-known.example')
      Instance.refresh
      with_redis { |redis| redis.del('unique_subdomains_for:probe-known.example') }

      described_class.create!(domain: 'probe-known.example')

      with_redis { |redis| expect(redis.exists?('unique_subdomains_for:probe-known.example')).to be false }
    end

    it 'defers the effects until the caller transaction commits' do
      ApplicationRecord.transaction do
        described_class.create!(domain: 'probe-deferred.example')
        expect(Instance.exists?(domain: 'probe-deferred.example')).to be false
      end

      expect(Instance.exists?(domain: 'probe-deferred.example')).to be true
      with_redis { |redis| expect(redis.exists?('unique_subdomains_for:probe-deferred.example')).to be true }
    end

    it 'runs no effect when the caller transaction rolls back' do
      expect do
        ApplicationRecord.transaction do
          described_class.create!(domain: 'probe-rollback.example')
          raise ActiveRecord::Rollback
        end
      end.to_not change(described_class, :count)

      expect(Instance.exists?(domain: 'probe-rollback.example')).to be false
      with_redis { |redis| expect(redis.exists?('unique_subdomains_for:probe-rollback.example')).to be false }
    end

    it 'does not refresh the instances view on destroy' do
      record = described_class.create!(domain: 'probe-destroy.example')
      expect(Instance.exists?(domain: 'probe-destroy.example')).to be true

      described_class.destroy(record)

      expect(record).to be_destroyed
      expect(Instance.exists?(domain: 'probe-destroy.example')).to be true
      expect(described_class.count).to eq 0
    end
  end

  describe 'polymorphic log target' do
    it 'keeps the persisted admin action log type' do
      record = described_class.create!(domain: 'log.example')
      account = Fabricate(:account)

      log = Admin::ActionLog.create!(account: account, action: 'create', target: record)

      expect(log.target_type).to eq 'DomainAllow'
      expect(log.target_id).to eq record.id
      expect(log.human_identifier).to eq 'log.example'
    end
  end
end
