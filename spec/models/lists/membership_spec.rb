# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Lists::Membership do
  let(:owner) { Fabricate(:account) }
  let(:list) { Lists::List.create!(owner, title: 'membership') }

  describe 'follow resolution' do
    it 'sets the follow when the owner follows the account' do
      follow = Fabricate(:follow, account: owner)
      membership = described_class.create!(list:, account: follow.target_account)

      expect(membership).to have_attributes(follow_id: follow.id, follow_request_id: nil)
    end

    it 'sets the follow request when the owner has a pending request' do
      follow_request = fabricate_follow_request(account: owner)
      membership = described_class.create!(list:, account: follow_request.target_account)

      expect(membership).to have_attributes(follow_id: nil, follow_request_id: follow_request.id)
    end

    it 'uses one eligibility read and one write when a direct follow and request both exist', :aggregate_failures do
      member = Fabricate(:account)
      fabricate_follow_request(account: owner, target_account: member)
      follow = Fabricate(:follow, account: owner, target_account: member)
      list_id = list.id
      records = nil

      expect(statement_dispatches { records = described_class.create!(list:, account: member) }).to eq(2)
      expect(records).to have_attributes(list_id: list_id, follow_id: follow.id, follow_request_id: nil)
    end

    it 'needs no follow when the owner is the account' do
      membership = described_class.create!(list:, account: owner)

      expect(membership).to have_attributes(follow_id: nil, follow_request_id: nil)
    end
  end

  describe 'validations' do
    it 'rejects an account the owner does not follow' do
      expect { described_class.create!(list:, account: Fabricate(:account)) }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Account must be a followed account')
    end

    it 'rejects a duplicate membership with the stock message' do
      follow = Fabricate(:follow, account: owner)
      described_class.create!(list:, account: follow.target_account)

      expect { described_class.create!(list:, account: follow.target_account) }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Account is already on the list')
    end

    it 'keeps an existing row valid (uniqueness excludes itself)' do
      membership = described_class.create!(list:, account: owner)

      expect(described_class.find(membership.id)).to be_valid
    end
  end

  describe 'queries' do
    it 'finds rows by list, account and id' do
      membership = described_class.create!(list:, account: owner)

      expect(described_class.for_list(list.id).map(&:id)).to contain_exactly(membership.id)
      expect(described_class.for_account(owner.id).map(&:id)).to contain_exactly(membership.id)
      expect(described_class.exists?(id: membership.id)).to be(true)
      expect(described_class.exists?(list_id: list.id, account_id: owner.id)).to be(true)
      expect(described_class.exists?(list_id: list.id, account_id: Fabricate(:account).id)).to be(false)
    end

    it 'finds only the lists containing the selected follow edges', :aggregate_failures do
      follow = Fabricate(:follow, account: owner)
      described_class.create!(list:, account: follow.target_account)
      other_follow = Fabricate(:follow, target_account: follow.target_account)
      other_list = Lists::List.create!(other_follow.account, title: 'other')
      described_class.create!(list: other_list, account: other_follow.target_account)

      expect(described_class.lists_for_follow_ids([follow.id])).to eq([list])
      expect(described_class.lists_for_follow_ids([follow.id, other_follow.id])).to eq([list, other_list])
      expect(statement_dispatches { expect(described_class.lists_for_follow_ids([])).to be_empty }).to eq(0)
    end
  end
end
