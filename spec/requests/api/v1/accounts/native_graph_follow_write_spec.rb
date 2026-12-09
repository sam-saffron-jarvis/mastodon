# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Graph follow write stock dispatch', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:account) }
  let(:actor) { user.account }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(LocalNotificationWorker).to receive(:perform_async)
    allow(MergeWorker).to receive_messages(perform_async: nil, push_bulk: nil)
    allow(ActivityPub::DeliveryWorker).to receive(:perform_async)
  end

  after do
    Account.where(id: [actor.id, target.id]).delete_all
  end

  it 'retains open-local creation, limits, counters, home-feed state and subsequent options updates', :aggregate_failures do
    expect(request_follow(params: { reblogs: false })).to include(endpoint: :account_follow, path: :stock)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(following: true, requested: false, showing_reblogs: false)
    expect(follows_remaining).to eq('399')
    relation = actor.active_relationships.find_by!(target_account: target)
    expect(URI.parse(relation.uri).host).to eq(Rails.configuration.x.local_domain)
    expect(actor.reload.following_count).to eq(1)
    expect(target.reload.followers_count).to eq(1)
    expect(HomeFeed.new(actor).regenerating?).to be(true)

    expect(request_follow(params: { notify: true, languages: %w(en es) })).to include(path: :stock)
    expect(response.parsed_body).to include(following: true, notifying: true, languages: %w(en es), showing_reblogs: false)
    expect(follows_remaining).to eq('399')
    expect(actor.active_relationships.sole).to eq(relation)
    expect(LocalNotificationWorker).to have_received(:perform_async).with(target.id, relation.id, 'Follow', 'follow').once
    expect(MergeWorker).to have_received(:perform_async).with(target.id, actor.id, 'home').once
    expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
  end

  context 'with a locked local target' do
    let!(:target) { Fabricate(:account, locked: true) }

    it 'creates and edits a follow request without merging feeds or incrementing counters', :aggregate_failures do
      expect(request_follow).to include(path: :stock)
      expect(response.parsed_body).to include(following: false, requested: true)
      follow_request = FollowRequests.find_pair!(actor, target)

      expect(request_follow(params: { reblogs: false })).to include(path: :stock)
      expect(response.parsed_body).to include(following: false, requested: true, showing_reblogs: false)
      expect(FollowRequests.find_pair!(actor, target).id).to eq(follow_request.id)
      expect(actor.reload.following_count).to eq(0)
      expect(LocalNotificationWorker).to have_received(:perform_async).with(target.id, follow_request.id, 'FollowRequest', 'follow_request').once
      expect(MergeWorker).to_not have_received(:perform_async)
    end
  end

  context 'with a remote ActivityPub target' do
    let!(:target) { Fabricate(:remote_account, protocol: :activitypub) }

    it 'keeps the pending request and only prepares the stock ActivityPub delivery', :aggregate_failures do
      expect(request_follow).to include(path: :stock)
      expect(response.parsed_body).to include(following: true, requested: false) # Stock response for an open remote target.
      expect(FollowRequests.find_pair!(actor, target).target_account_id).to eq(target.id)
      expect(ActivityPub::DeliveryWorker).to have_received(:perform_async).with(match_json_values(type: 'Follow'), actor.id, target.inbox_url, { 'bypass_availability' => true }).once
      expect(LocalNotificationWorker).to_not have_received(:perform_async)
    end

    it 'leaves domain blocking rejection unchanged', :aggregate_failures do
      actor.block_domain!(target.domain)
      expect_stock_rejection
    end
  end

  it 'leaves outgoing account blocking rejection unchanged' do
    actor.block!(target)
    expect_stock_rejection
  end

  it 'leaves incoming account blocking rejection unchanged' do
    target.block!(actor)
    expect_stock_rejection
  end

  it 'keeps self-follow rejection ahead of dispatch', :aggregate_failures do
    expect(request_follow(account: actor)).to be_nil
    expect(response).to have_http_status(403)
    expect(actor.active_relationships).to be_empty
  end

  def follows_remaining
    RateLimiter.new(actor, family: :follows).to_headers.fetch('X-RateLimit-Remaining')
  end

  def expect_stock_rejection
    expect(request_follow(opt_in: false)).to be_nil
    expect(response).to have_http_status(403)
    stock_body = response.parsed_body
    expect(request_follow).to include(path: :stock)
    expect(response).to have_http_status(403)
    expect(response.parsed_body).to eq(stock_body)
    expect(actor.active_relationships).to be_empty
    expect(actor).to_not be_requested(target)
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
  end

  def request_follow(account: target, params: {}, opt_in: true)
    request_headers = opt_in ? headers.merge('X-Qsql-Write' => '1') : headers
    events = capture_notifications('native.write_spike') do
      post "/api/v1/accounts/#{account.id}/follow", headers: request_headers, params:, as: :json
    end
    events.sole.payload unless events.empty?
  end
end
