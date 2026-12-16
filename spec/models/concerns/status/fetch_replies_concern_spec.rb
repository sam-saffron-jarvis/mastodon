# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FederationReplies::FetchPolicy do
  let!(:alice)  { Fabricate(:account, username: 'alice') }
  let!(:bob)    { Fabricate(:account, username: 'bob', domain: 'other.com') }

  let!(:account) { alice }
  let!(:status_old) { Fabricate(:status, account: account, fetched_replies_at: 1.year.ago, created_at: 1.year.ago) }
  let!(:status_fetched_recently) { Fabricate(:status, account: account, fetched_replies_at: 1.second.ago, created_at: 1.year.ago) }
  let!(:status_created_recently) { Fabricate(:status, account: account, created_at: 1.second.ago) }
  let!(:status_never_fetched) { Fabricate(:status, account: account, created_at: 1.year.ago) }

  describe '#should_fetch_replies?' do
    let(:statuses) { [status_old, status_fetched_recently, status_created_recently, status_never_fetched].select(&:should_fetch_replies?) }

    context 'with a local status' do
      it 'never fetches local replies' do
        expect(statuses).to eq([])
      end
    end

    context 'with a remote status' do
      let(:account) { bob }

      it 'fetches correct statuses' do
        expect(statuses)
          .to include(status_old)
          .and include(status_never_fetched)
          .and not_include(status_fetched_recently)
          .and not_include(status_created_recently)
      end
    end
  end

  describe 'stored replies that should not be refreshed' do
    let(:statuses) { [status_old, status_fetched_recently, status_created_recently, status_never_fetched] }
    let(:uris) do
      Status.read do |db|
        ActivityPubReplyFilterQueries::DoNotUpdateUris.call(db, uris: statuses.map(&:uri), **described_class.cutoffs)
      end
    end

    context 'with a local status' do
      it 'does not fetch local statuses' do
        expect(uris).to include(status_old.uri, status_never_fetched.uri, status_fetched_recently.uri, status_created_recently.uri)
      end
    end

    context 'with a remote status' do
      let(:account) { bob }

      it 'fetches correct statuses' do
        expect(uris)
          .to not_include(status_old.uri)
          .and not_include(status_never_fetched.uri)
          .and include(status_fetched_recently.uri)
          .and include(status_created_recently.uri)
      end
    end
  end

  describe 'stored unsubscribed replies' do
    let(:parent) { Fabricate(:status, account: alice) }
    let(:unsubscribed_uris) do
      Status.read do |db|
        ActivityPubReplyFilterQueries::UnsubscribedReplyUris.call(db, parent_id: parent.id, uris: [], limit: 10)
      end
    end
    let!(:spike)  { Fabricate(:account, username: 'spike', domain: 'other.com') }
    let!(:status) { Fabricate(:status, account: bob, thread: parent, updated_at: 1.day.ago) }

    context 'when the status is from an account with only remote followers after last update' do
      before do
        Fabricate(:follow, account: spike, target_account: bob)
      end

      it 'shows the status as unsubscribed' do
        expect(unsubscribed_uris).to eq([status.uri])
      end
    end

    context 'when the status is from an account with only remote followers before last update' do
      before do
        Fabricate(:follow, account: spike, target_account: bob, created_at: 2.days.ago)
      end

      it 'shows the status as unsubscribed' do
        expect(unsubscribed_uris).to eq([status.uri])
      end
    end

    context 'when status is from account with local followers after last update' do
      before do
        Fabricate(:follow, account: alice, target_account: bob)
      end

      it 'shows the status as unsubscribed' do
        expect(unsubscribed_uris).to eq([status.uri])
      end
    end

    context 'when status is from account with local followers before last update' do
      before do
        Fabricate(:follow, account: alice, target_account: bob, created_at: 2.days.ago)
      end

      it 'does not show the status as unsubscribed' do
        expect(unsubscribed_uris).to be_empty
      end
    end

    context 'when the status has no followers' do
      it 'shows the status as unsubscribed' do
        expect(unsubscribed_uris).to eq([status.uri])
      end
    end
  end
end
