# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Instance do
  before { described_class.refresh }

  it 'limits fallback peer search in SQL, escapes wildcards, and excludes blocked peers from search batches', :aggregate_failures do
    Fabricate(:account, domain: 'aa.example')
    Fabricate(:account, domain: 'ab.example')
    Fabricate(:account, domain: 'ac.example')
    Fabricate(:domain_block, domain: 'ab.example')

    expect(described_class.search_peer_domains('a', limit: 1)).to eq(['aa.example'])
    expect(described_class.search_peer_domains('a', limit: 3)).to eq(%w(aa.example ac.example))
    expect(described_class.search_peer_domains('a_', limit: 3)).to be_empty
    batches = described_class.each_searchable_batch(batch_size: 1_000).flat_map { |batch| batch.map(&:domain) }
    expect(batches).to include('aa.example', 'ac.example')
    expect(batches).not_to include('ab.example')
  end

  describe 'Scopes' do
    describe '#searchable' do
      let(:expected_domain) { 'host.example' }
      let(:blocked_domain) { 'other.example' }

      before do
        Fabricate :account, domain: expected_domain
        Fabricate :account, domain: blocked_domain
        Fabricate :domain_block, domain: blocked_domain
      end

      it 'returns records not domain blocked' do
        results = described_class.public_peer_domains

        expect(results)
          .to include(expected_domain)
          .and not_include(blocked_domain)
      end
    end

    describe '#matches_domain' do
      let(:host_domain) { 'host.example.com' }
      let(:dash_domain) { 'host-other.example.com' }
      let(:other_domain) { 'other.example' }

      before do
        Fabricate :account, domain: host_domain
        Fabricate :account, domain: dash_domain
        Fabricate :account, domain: other_domain
      end

      it 'returns matching records' do
        expect(InstanceFilter.new(by_domain: 'host.exa').page(1).map(&:domain))
          .to include(host_domain)
          .and not_include(other_domain)

        expect(InstanceFilter.new(by_domain: 'ple.com').page(1).map(&:domain))
          .to include(host_domain)
          .and not_include(other_domain)

        expect(InstanceFilter.new(by_domain: 'example').page(1).map(&:domain))
          .to include(host_domain)
          .and include(other_domain)

        expect(InstanceFilter.new(by_domain: 'host_').page(1).map(&:domain)) # Preserve SQL wildcards
          .to include(host_domain)
          .and include(dash_domain)
          .and not_include(other_domain)

        expect(InstanceFilter.new(by_domain: 'host%example.com').page(1).map(&:domain))
          .to contain_exactly(host_domain, dash_domain)
      end
    end

    describe '#by_domain_and_subdomains' do
      let(:exact_match_domain) { 'example.com' }
      let(:subdomain_domain) { 'foo.example.com' }
      let(:partial_domain) { 'grexample.com' }

      before do
        Fabricate(:account, domain: exact_match_domain)
        Fabricate(:account, domain: subdomain_domain)
        Fabricate(:account, domain: partial_domain)
      end

      it 'returns matching instances' do
        results = described_class.domain_family('example.com')

        expect(results)
          .to include(exact_match_domain)
          .and include(subdomain_domain)
          .and not_include(partial_domain)
      end
    end

    describe '#with_domain_follows' do
      let(:example_domain) { 'example.host' }
      let(:other_domain) { 'other.host' }
      let(:none_domain) { 'none.host' }

      before do
        example_account = Fabricate(:account, domain: example_domain)
        other_account = Fabricate(:account, domain: other_domain)
        Fabricate(:account, domain: none_domain)

        Fabricate :follow, account: example_account
        Fabricate :follow, target_account: other_account
      end

      it 'returns instances with domain accounts that have follows' do
        results = described_class.domains_with_follows(['example.host', 'other.host', 'none.host'])

        expect(results)
          .to include(example_domain)
          .and include(other_domain)
          .and not_include(none_domain)
      end
    end
  end
end
