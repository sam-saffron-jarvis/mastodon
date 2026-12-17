# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountFilter do
  describe 'with empty params' do
    it 'excludes instance actor by default' do
      filter = described_class.new({})

      account = Fabricate(:account)
      Account.representative
      expect(filter.page(1)).to contain_exactly(account)
    end
  end

  it 'does not skip matching accounts when each action changes the filter', :aggregate_failures do
    accounts = Array.new(3) { Fabricate(:account, domain: 'batch.test') }
    filter = described_class.new(by_domain: 'batch.test', status: 'active')
    expect(filter.page(2, limit: 1)).to eq([accounts.second])
    expect(filter.page(4, limit: 1).total_count).to eq(3)
    expect(filter.cursor_page(limit: 1, min_id: accounts.first.id)).to eq([accounts.second])

    seen = []
    filter.each_matching(batch_size: 1) do |account|
      account.update!(suspended_at: Time.current)
      seen << account.id
    end
    expect(seen).to eq(accounts.reverse.map(&:id))
    expect(filter.page(1)).to be_empty
  end

  describe 'with invalid params' do
    it 'raises with key error' do
      filter = described_class.new(wrong: true)

      expect { filter.page(1) }.to raise_error(/wrong/)
    end
  end

  describe 'with origin and by_domain interacting' do
    let!(:local_account) { Fabricate(:account, domain: nil) }
    let!(:remote_account_one) { Fabricate(:account, domain: 'example.org') }
    let(:remote_account_two) { Fabricate(:account, domain: 'other.domain') }

    it 'works with domain first and origin remote' do
      filter = described_class.new(by_domain: 'example.org', origin: 'remote')
      expect(filter.page(1)).to contain_exactly(remote_account_one)
    end

    it 'works with domain last and origin remote' do
      filter = described_class.new(origin: 'remote', by_domain: 'example.org')
      expect(filter.page(1)).to contain_exactly(remote_account_one)
    end

    it 'works with domain first and origin local' do
      filter = described_class.new(by_domain: 'example.org', origin: 'local')
      expect(filter.page(1)).to contain_exactly(local_account)
    end

    it 'works with domain last and origin local' do
      filter = described_class.new(origin: 'local', by_domain: 'example.org')
      expect(filter.page(1)).to contain_exactly(remote_account_one)
    end
  end

  describe 'with username' do
    let!(:local_account) { Fabricate(:account, domain: nil, username: 'validUserName') }

    it 'works with @ at the beginning of the username' do
      filter = described_class.new(username: '@validUserName')
      expect(filter.page(1)).to contain_exactly(local_account)
    end

    it 'does not work with more than one @ at the beginning of the username' do
      filter = described_class.new(username: '@@validUserName')
      expect(filter.page(1)).to_not contain_exactly(local_account)
    end

    it 'does not work with @ outside the beginning of the username' do
      filter = described_class.new(username: 'validUserName@')
      expect(filter.page(1)).to_not contain_exactly(local_account)
    end
  end
end
