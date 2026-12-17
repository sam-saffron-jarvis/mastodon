# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Lists::List do
  let(:account) { Fabricate(:account) }
  let(:other_account) { Fabricate(:account) }

  describe 'validations' do
    it 'rejects a blank title' do
      expect { described_class.create!(account, title: '') }
        .to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Title can't be blank")
    end

    it 'rejects a title longer than the stock limit' do
      expect { described_class.create!(account, title: 'x' * 257) }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Title is too long (maximum is 256 characters)')
    end

    it 'rejects an unknown replies policy with the stock message' do
      expect { described_class.create!(account, title: 'a list', replies_policy: 'whatever') }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Replies policy is not included in the list')
    end

    it 'rejects an empty replies policy' do
      expect { described_class.create!(account, title: 'a list', replies_policy: '') }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Replies policy is not included in the list')
    end

    it 'lets PostgreSQL reject a nil exclusive value like the stock model' do
      expect { described_class.create!(account, title: 'list', exclusive: '') }
        .to raise_error(ActiveRecord::NotNullViolation)
    end

    it 'applies the per-account limit on create only' do
      stub_const('Lists::List::PER_ACCOUNT_LIMIT', 1)
      list = described_class.create!(account, title: 'first')

      expect { described_class.create!(account, title: 'second') }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: You have reached the maximum number of lists')

      expect { list.update!(title: 'renamed') }.to_not raise_error
    end
  end

  describe '.create!' do
    it 'stores defaults and returns the row' do
      list = described_class.create!(account, title: 'A list')

      expect(list).to have_attributes(
        id: be_present,
        account_id: account.id,
        title: 'A list',
        replies_policy: 'list',
        exclusive: false
      )
      expect(list.created_at).to be_present
      expect(list.updated_at).to be_present
    end

    it 'casts replies policy labels, symbols and exclusive strings' do
      list = described_class.create!(account, title: 'A list', replies_policy: :followed, exclusive: 'true')

      expect(list).to have_attributes(replies_policy: 'followed', exclusive: true)
      expect(list.show_followed?).to be(true)
      expect(list.show_list?).to be(false)
    end

    it 'accepts an account object with string-keyed params' do
      params = ActionController::Parameters.new(title: 'My list', replies_policy: 'none', exclusive: 'true')
      list = described_class.create!(account, params.permit(:title, :replies_policy, :exclusive))

      expect(list).to have_attributes(title: 'My list', replies_policy: 'none', exclusive: true)
    end
  end

  describe '#update!' do
    it 'only updates changed fields and keeps updated_at for a no-op' do
      list = described_class.create!(account, title: 'my list')
      before = list.updated_at

      list.update!(title: 'my list')

      expect(list.updated_at).to eq(before)
      expect(described_class.find_owned!(account.id, list.id).title).to eq('my list')
    end

    it 'updates title, replies policy and exclusive' do
      list = described_class.create!(account, title: 'my list')

      list.update!(title: 'list', replies_policy: 'followed', exclusive: 'true')

      expect(described_class.find_owned!(account.id, list.id))
        .to have_attributes(title: 'list', replies_policy: 'followed', exclusive: true)
    end

    it 'rejects an invalid replies policy and leaves the row alone' do
      list = described_class.create!(account, title: 'my list')

      expect { list.update!(replies_policy: 'nope') }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Replies policy is not included in the list')
      expect(described_class.find_owned!(account.id, list.id).replies_policy).to eq('list')
    end

    it 'rejects an empty title' do
      list = described_class.create!(account, title: 'my list')

      expect { list.update!(title: '') }
        .to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Title can't be blank")
    end
  end

  describe 'finders' do
    it 'returns owned rows without imposing an order' do
      first = described_class.create!(account, title: 'first')
      second = described_class.create!(account, title: 'second')
      described_class.create!(other_account, title: 'foreign')

      expect(described_class.owned(account.id)).to contain_exactly(first, second)
      expect(described_class.owned_count(account.id)).to eq(2)
    end

    it 'only finds owned rows' do
      foreign = described_class.create!(other_account, title: 'foreign')

      expect { described_class.find_owned!(account.id, foreign.id) }
        .to raise_error(ActiveRecord::RecordNotFound)
      expect(described_class.find!(foreign.id).id).to eq(foreign.id)
    end

    it 'reads an unknown stored replies policy as nil like the stock enum' do
      ApplicationRecord.connection.execute(<<~SQL.squish)
        INSERT INTO lists (id, account_id, title, replies_policy, exclusive, created_at, updated_at)
        VALUES (999001, #{account.id}, 'legacy', 99, FALSE, NOW(), NOW())
      SQL

      list = described_class.find!(999_001)

      expect(list.replies_policy).to be_nil
      expect(list.valid?).to be(false)
    end

    it 'matches the stock primary-key coercion' do
      list = described_class.create!(account, title: 'id')

      expect(described_class.find_owned!(account.id, "#{list.id}abc").id).to eq(list.id)
      expect(described_class.find_owned!(account.id, " #{list.id}").id).to eq(list.id)

      ['abc', '-1', '99999999999999999999'].each do |raw|
        expect { described_class.find_owned!(account.id, raw) }
          .to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  describe '#destroy!' do
    it 'removes memberships and the row, and cleans both list feed keys' do
      list = described_class.create!(account, title: 'destroy')
      member = Fabricate(:account)
      account.follow!(member)
      list.add_members!(member)
      redis.zadd("feed:list:#{list.id}", 1, '1')
      redis.zadd("feed:list:#{list.id}:reblogs", 1, '2')

      list.destroy!

      expect(described_class.owned(account.id)).to be_empty
      expect(Lists::Membership.for_list(list.id)).to be_empty
      expect(redis.exists("feed:list:#{list.id}", "feed:list:#{list.id}:reblogs")).to eq(0)
    end

    it 'raises not found for a foreign or missing list' do
      foreign = described_class.create!(other_account, title: 'foreign')

      expect { described_class.destroy_owned!(account.id, foreign.id) }
        .to raise_error(ActiveRecord::RecordNotFound)
      expect(described_class.find!(foreign.id)).to be_present
    end
  end

  describe 'feed members' do
    it 'reads only active members and their last post times in bounded pages', :aggregate_failures do
      stub_const('Lists::FeedMembers::BATCH_SIZE', 2)
      list = described_class.create!(account, title: 'feed')
      foreign = described_class.create!(other_account, title: 'foreign')
      followed = Fabricate.times(3, :account)
      pending = Fabricate(:account)
      foreign.add_members!(other_account)
      followed.each { |member| account.follow!(member) }
      fabricate_follow_request(account: account, target_account: pending)
      list.add_members!([*followed, account, pending])
      status = Fabricate(:status, account: followed.first)
      last_status_at = followed.first.reload.last_status_at
      expect(last_status_at.to_i).to eq(status.created_at.to_i)

      rows = nil
      expect(statement_dispatches { rows = Lists::FeedMembers.each(list.id).to_a }).to eq(2)
      expect(rows.map(&:account_id)).to eq(followed.map(&:id).sort)
      expect(rows.find { |row| row.account_id == followed.first.id }.last_status_at.to_i).to eq(last_status_at.to_i)
    end
  end

  describe '#add_members!' do
    it 'persists the follow link and removes the selected membership' do
      list = described_class.create!(account, title: 'view')
      member = Fabricate(:account)
      account.follow!(member)

      list.add_members!(member)

      expect(Account.by_ids(list.member_account_ids)).to contain_exactly(member)
      expect(Lists::Membership.exists?(list_id: list.id, account_id: member.id)).to be(true)
      expect(Lists::Membership.for_list(list.id).sole).to have_attributes(account_id: member.id, follow_id: be_present)
      expect(Lists::FeedMembers.each(list.id).map(&:account_id)).to eq([member.id])

      other = described_class.create!(account, title: 'other')
      other.add_members!(member)
      Lists::ManageMembers.remove!(list, [member.id])
      expect(other.member_account_ids).to eq([member.id])

      expect(Account.by_ids(list.member_account_ids)).to be_empty
    end

    it 'keeps the selected memberships when enqueuing an unmerge fails' do
      list = described_class.create!(account, title: 'view')
      member = Fabricate(:account)
      account.follow!(member)
      list.add_members!(member)
      allow(UnmergeWorker).to receive(:push_bulk).with([member.id]).and_raise(IOError, 'queue unavailable')

      expect { Lists::ManageMembers.remove!(list, [member.id]) }.to raise_error(IOError, 'queue unavailable')
      expect(list.member_account_ids).to eq([member.id])
    end

    it 'rolls back all memberships if one account is not followed' do
      followed = Fabricate(:account)
      unfollowed = Fabricate(:account)
      account.follow!(followed)
      list = described_class.create!(account, title: 'mixed')

      expect { list.add_members!([followed, unfollowed]) }
        .to raise_error(ActiveRecord::RecordInvalid)
      expect(Account.by_ids(list.member_account_ids)).to be_empty
    end
  end
end
