# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Export do
  subject { described_class.new(account) }

  let(:account) { Fabricate(:account) }
  let(:target_accounts) do
    [
      Fabricate(:account),
      Fabricate(:account, username: 'one', domain: 'local.host'),
    ]
  end

  describe '#to_bookmarks_csv' do
    let!(:bookmark) { Fabricate(:bookmark, account: account) }
    let(:export) { CSV.parse(subject.to_bookmarks_csv) }
    let!(:second_bookmark) { Fabricate(:bookmark, account: account) }
    let!(:bookmark_of_soft_deleted) { Fabricate(:bookmark, account: account) }

    before do
      bookmark_of_soft_deleted.status.discard
    end

    it 'returns a csv of bookmarks in descending bookmark order' do
      expect(export).to eq([
        [ActivityPub::TagManager.instance.uri_for(second_bookmark.status)],
        [ActivityPub::TagManager.instance.uri_for(bookmark.status)],
      ])
    end
  end

  describe '#to_blocked_accounts_csv' do
    before { target_accounts.each { |target_account| account.block!(target_account) } }

    let(:export) { CSV.parse(subject.to_blocked_accounts_csv) }

    it 'returns a csv of the blocked accounts' do
      expect(export)
        .to contain_exactly(
          include('one@local.host'),
          include(be_present)
        )
    end
  end

  describe '#to_muted_accounts_csv' do
    before { target_accounts.each { |target_account| account.mute!(target_account) } }

    let(:export) { CSV.parse(subject.to_muted_accounts_csv) }

    it 'returns a csv of the muted accounts' do
      expect(export)
        .to contain_exactly(
          contain_exactly('Account address', 'Hide notifications'),
          include('one@local.host', 'true'),
          include(be_present)
        )
    end
  end

  describe '#to_following_accounts_csv' do
    before { target_accounts.each { |target_account| account.follow!(target_account) } }

    let(:export) { CSV.parse(subject.to_following_accounts_csv) }

    it 'returns a csv of the following accounts' do
      expect(export)
        .to contain_exactly(
          contain_exactly('Account address', 'Show boosts', 'Notify on new posts', 'Languages'),
          include('one@local.host', 'true', 'false', be_blank),
          include(be_present)
        )
    end
  end

  describe '#to_lists_csv' do
    it 'exports only owned memberships and their handles in one projected statement', :aggregate_failures do
      local, remote = target_accounts
      account.follow!(local)
      fabricate_follow_request(account: account, target_account: remote)
      list = Fabricate(:list, account: account, title: 'A, list')
      list.add_members!([local, remote])
      Fabricate(:list, account: account, title: 'Empty list')
      foreign = Fabricate(:list, account: remote, title: 'Foreign list')
      foreign.add_members!(remote)
      remote.update_column(:requested_deletion_at, Time.current)

      csv = nil
      expect(statement_dispatches { csv = subject.to_lists_csv }).to eq(1)
      expect(CSV.parse(csv)).to contain_exactly(['A, list', local.local_username_and_domain], ['A, list', 'one@local.host'])
    end

    it 'continues across lists and within a list without repeating members', :aggregate_failures do
      stub_const('Lists::Export::BATCH_SIZE', 2)
      first = Fabricate(:list, account: account, title: 'First')
      second = Fabricate(:list, account: account, title: 'Second')
      target_accounts.each { |member| account.follow!(member) }
      first.add_members!([account, *target_accounts])
      second.add_members!(account)

      expected = [account, *target_accounts].sort_by(&:id).map do |member|
        ['First', member.local? ? member.local_username_and_domain : member.acct]
      end
      expected << ['Second', account.local_username_and_domain]
      expect(CSV.parse(subject.to_lists_csv)).to eq(expected)
    end
  end

  describe '#to_blocked_domains_csv' do
    before { Fabricate.times(2, :account_domain_block, account: account) }

    let(:export) { CSV.parse(subject.to_blocked_domains_csv) }

    it 'returns a csv of the blocked domains' do
      expect(export)
        .to contain_exactly(
          include(/example/),
          include(/example/)
        )
    end
  end
end
