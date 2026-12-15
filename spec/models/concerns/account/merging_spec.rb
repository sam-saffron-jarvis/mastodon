# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Account::Merging do
  let!(:account) { Fabricate(:account) }

  describe '#merge_with!' do
    let(:other_account) { Fabricate(:account) }
    let!(:status) { Fabricate(:status, account: other_account) }
    let!(:follow) { Fabricate(:follow, account: other_account) }
    let!(:reverse_follow) { Fabricate(:follow, target_account: other_account) }

    it 'reattributes records' do
      expect { account.merge_with!(other_account) }
        .to change { status.reload.account_id }.to(account.id)
        .and change { follow.reload.account_id }.to(account.id)
        .and change { reverse_follow.reload.target_account_id }.to(account.id)
    end

    it 'reattributes hashtag follows, skipping a tag both accounts already follow' do
      shared_tag = Fabricate(:tag)
      only_other = Fabricate(:tag)
      create_tag_follow(account:, tag: shared_tag)
      create_tag_follow(account: other_account, tag: shared_tag)
      create_tag_follow(account: other_account, tag: only_other)

      account.merge_with!(other_account)

      expect(TagFollows.tag_ids_for(account)).to contain_exactly(shared_tag.id, only_other.id)
      # Stock skipped the conflicting row instead of deleting it; the other
      # account's record is removed later with the account itself.
      expect(TagFollows.tag_ids_for(other_account)).to eq([shared_tag.id])
    end
  end

  it 'reattributes notes on both sides without overwriting notes on the surviving account' do
    duplicate = Fabricate(:account)
    target = Fabricate(:account)
    outgoing = Fabricate(:account_note, account: duplicate)
    incoming = Fabricate(:account_note, target_account: duplicate)
    conflicting = Fabricate(:account_note, account: duplicate, target_account: target, comment: 'Duplicate note')
    kept = Fabricate(:account_note, account: account, target_account: target, comment: 'Keep this private note')

    account.merge_with!(duplicate)

    expect(outgoing.reload.account_id).to eq(account.id)
    expect(incoming.reload.target_account_id).to eq(account.id)
    expect(conflicting.reload.account_id).to eq(duplicate.id)
    expect(kept.reload.comment).to eq('Keep this private note')
  end

  it 'moves collection ownership and membership, leaving conflicting rows for duplicate cleanup' do
    duplicate = Fabricate(:account)
    owned = Fabricate(:collection, account: duplicate)
    single = Fabricate(:collection_item, account: duplicate)
    conflicting = Fabricate(:collection_item, account: duplicate, collection: owned)
    existing = Fabricate(:collection_item, account: account, collection: owned)

    account.merge_with!(duplicate)

    expect(owned.reload.account_id).to eq(account.id)
    expect(single.reload.account_id).to eq(account.id)
    expect(conflicting.reload.account_id).to eq(duplicate.id)
    expect(existing.reload.account_id).to eq(account.id)
  end
end
