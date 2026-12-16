# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Lists native membership endpoints', clean_committed_records: true, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:lists write:lists'

  before { Setting.registrations_mode = 'open' }

  let(:list) { Lists::List.create!(user.account, title: 'memberships') }
  let(:member) { Fabricate(:account) }
  let(:path) { "/api/v1/lists/#{list.id}/accounts" }

  describe 'POST /api/v1/lists/:id/accounts' do
    it 'inserts through qsql and enqueues a merge for an active follow', :aggregate_failures do
      follow = user.account.follow!(member)

      events = capture_notifications('sql.qsql') do
        post path, headers: headers, params: { account_ids: [member.id.to_s] }
      end

      expect(response).to have_http_status(200)
      expect(Lists::Membership.for_list(list.id).sole)
        .to have_attributes(account_id: member.id, follow_id: follow.id, follow_request_id: nil)
      expect(MergeWorker).to have_enqueued_sidekiq_job(member.id, list.id, 'list')
      expect(events.map { |event| event.payload[:label] }).to include('ListQueries::InsertMembership')
    end

    it 'stores a pending follow request without a merge job', :aggregate_failures do
      follow_request = fabricate_follow_request(account: user.account, target_account: member)

      post path, headers: headers, params: { account_ids: [member.id.to_s] }

      expect(response).to have_http_status(200)
      expect(Lists::Membership.for_list(list.id).sole)
        .to have_attributes(follow_id: nil, follow_request_id: follow_request.id)
      expect(MergeWorker).to_not have_enqueued_sidekiq_job(member.id, list.id, 'list')
    end

    it 'accepts the owner as a member without following themselves' do
      post path, headers: headers, params: { account_ids: [user.account.id.to_s] }

      expect(response).to have_http_status(200)
      expect(Lists::Membership.for_list(list.id).sole)
        .to have_attributes(account_id: user.account.id, follow_id: nil, follow_request_id: nil)
    end

    it 'rejects an unfollowed account with the stock message', :aggregate_failures do
      post path, headers: headers, params: { account_ids: [member.id.to_s] }

      expect(response).to have_http_status(422)
      expect(response.parsed_body['error']).to eq('Validation failed: Account must be a followed account')
      expect(Lists::Membership.for_list(list.id)).to be_empty
    end

    it 'rejects a duplicate with the stock message', :aggregate_failures do
      user.account.follow!(member)
      post path, headers: headers, params: { account_ids: [member.id.to_s] }

      post path, headers: headers, params: { account_ids: [member.id.to_s] }

      expect(response).to have_http_status(422)
      expect(response.parsed_body['error']).to eq('Validation failed: Account is already on the list')
      expect(Lists::Membership.for_list(list.id).size).to eq(1)
    end

    it 'rolls back earlier inserts when a later account is invalid', :aggregate_failures do
      user.account.follow!(member)
      fresh = Fabricate(:account)
      user.account.follow!(fresh)

      post path, headers: headers, params: { account_ids: [fresh.id.to_s, member.id.to_s] }
      expect(response).to have_http_status(200)

      duplicate_target = Fabricate(:account)
      user.account.follow!(duplicate_target)

      post path, headers: headers, params: { account_ids: [duplicate_target.id.to_s, member.id.to_s] }

      expect(response).to have_http_status(422)
      expect(Lists::Membership.for_list(list.id).map(&:account_id)).to contain_exactly(fresh.id, member.id)
    end

    it 'returns not found for an empty id list like the stock Account.find' do
      post path, headers: headers, params: { account_ids: [] }

      expect(response).to have_http_status(404)
      expect(response.parsed_body).to eq('error' => 'Record not found')
    end

    it 'returns not found for a foreign list and leaves it untouched' do
      foreign = Lists::List.create!(Fabricate(:account), title: 'foreign')
      user.account.follow!(member)

      post "/api/v1/lists/#{foreign.id}/accounts", headers: headers, params: { account_ids: [member.id.to_s] }

      expect(response).to have_http_status(404)
      expect(Lists::Membership.for_list(foreign.id)).to be_empty
    end
  end

  describe 'DELETE /api/v1/lists/:id/accounts' do
    it 'removes only the selected membership and enqueues an unmerge', :aggregate_failures do
      other_list = Lists::List.create!(user.account, title: 'other')
      user.account.follow!(member)
      list.add_members!(member)
      other_list.add_members!(member)

      events = capture_notifications('sql.qsql') do
        delete path, headers: headers, params: { account_ids: [member.id.to_s] }
      end

      expect(response).to have_http_status(200)
      expect(Lists::Membership.for_list(list.id)).to be_empty
      expect(Lists::Membership.for_list(other_list.id).map(&:account_id)).to eq([member.id])
      expect(UnmergeWorker).to have_enqueued_sidekiq_job(member.id, list.id, 'list')
      labels = events.map { |event| event.payload[:label] }
      expect(labels).not_to include('AccountQueries::FindMany')
      expect(labels.grep(/\AListQueries::/)).to end_with('ListQueries::ActiveMemberIdsForAccounts', 'ListQueries::DeleteMembershipsForListAccounts')
    end

    it 'removes a pending membership without an unmerge', :aggregate_failures do
      fabricate_follow_request(account: user.account, target_account: member)
      list.add_members!(member)

      delete path, headers: headers, params: { account_ids: [member.id.to_s] }

      expect(response).to have_http_status(200)
      expect(Lists::Membership.for_list(list.id)).to be_empty
      expect(UnmergeWorker).to_not have_enqueued_sidekiq_job(member.id, list.id, 'list')
    end

    it 'is a no-op for unknown account ids' do
      user.account.follow!(member)
      list.add_members!(member)

      delete path, headers: headers, params: { account_ids: [0] }

      expect(response).to have_http_status(200)
      expect(Lists::Membership.for_list(list.id).map(&:account_id)).to eq([member.id])
    end
  end
end
