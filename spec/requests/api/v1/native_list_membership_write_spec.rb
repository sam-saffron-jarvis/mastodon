# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native list membership writes', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  around do |example|
    DatabaseCleaner.cleaning { example.run }
  ensure
    Rails.application.load_seed
    Setting.registrations_mode = 'open'
  end

  before { Setting.registrations_mode = 'open' }

  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }
  let(:list) { Fabricate(:list, account: user.account) }
  let(:member) { Fabricate(:account) }
  let(:path) { "/api/v1/lists/#{list.id}/accounts" }
  let(:membership_params) { { account_ids: [member.id.to_s] } }

  def probe_membership_write(&block)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/, &block)
    end
  end

  def expect_membership_write(events, endpoint, query)
    expect(events.select { |event| event.name == 'native.write_spike' }.map(&:payload))
      .to eq([{ endpoint: endpoint, path: :native, reason: :supported }])
    expect(events.map { |event| event.payload[:label] }).to include("NativeListMembershipWriteQueries::#{query}")
  end

  it 'adds one actively followed account and enqueues a merge', :aggregate_failures do
    follow = user.account.follow!(member)
    events = probe_membership_write { post path, headers: write_headers, params: membership_params }

    expect(response).to have_http_status(:ok)
    expect(list.list_accounts.sole).to have_attributes(account_id: member.id, follow_id: follow.id, follow_request_id: nil)
    expect(MergeWorker).to have_enqueued_sidekiq_job(member.id, list.id, 'list')
    expect_membership_write(events, :list_account_add, 'InsertMembership')
  end

  it 'removes the one selected membership and enqueues an unmerge', :aggregate_failures do
    other_list = Fabricate(:list, account: user.account)
    user.account.follow!(member)
    list.accounts << member
    other_list.accounts << member

    events = probe_membership_write { delete path, headers: write_headers, params: membership_params }

    expect(response).to have_http_status(:ok)
    expect(list.accounts.reload).to be_empty
    expect(other_list.accounts.reload).to contain_exactly(member)
    expect(UnmergeWorker).to have_enqueued_sidekiq_job(member.id, list.id, 'list')
    expect_membership_write(events, :list_account_remove, 'DeleteMembership')
  end

  it 'keeps a pending follow request on Rails without a merge job', :aggregate_failures do
    follow_request = Fabricate(:follow_request, account: user.account, target_account: member)
    events = probe_membership_write { post path, headers: write_headers, params: membership_params }

    expect(response).to have_http_status(:ok)
    expect(list.list_accounts.sole).to have_attributes(follow_id: nil, follow_request_id: follow_request.id)
    expect(MergeWorker).to_not have_enqueued_sidekiq_job(member.id, list.id, 'list')
    expect(events.map(&:payload)).to include(a_hash_including(endpoint: :list_account_add, path: :stock))
  end

  it 'keeps foreign lists behind the stock ownership lookup', :aggregate_failures do
    foreign_list = Fabricate(:list)
    events = probe_membership_write do
      post "/api/v1/lists/#{foreign_list.id}/accounts", headers: write_headers, params: membership_params
    end

    expect(response).to have_http_status(:not_found)
    expect(foreign_list.list_accounts).to be_empty
    expect(events.map(&:name)).to_not include('native.write_spike')
  end
end
