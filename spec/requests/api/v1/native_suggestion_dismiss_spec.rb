# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Suggestion dismissal' do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  let(:target) { Fabricate(:account) }
  let(:other) { Fabricate(:user).account }
  let(:own_key) { "follow_recommendations/#{user.account_id}" }
  let(:other_key) { "follow_recommendations/#{other.id}" }

  before do
    Rails.cache.write(own_key, [[target.id, [:featured]]])
    Rails.cache.write(other_key, [[target.id, [:featured]]])
  end

  it 'dismisses a suggestion only for the bearer owner, and a duplicate does not invalidate the cache again', :aggregate_failures do
    Setting.bootstrap_timeline_accounts = target.acct
    get '/api/v2/suggestions', headers: read_headers(user.account)
    expect(response.parsed_body.pluck(:account).pluck(:id)).to eq([target.id.to_s])

    labels = dismiss

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
    expect(labels.count('FollowRecommendationMuteQueries::Insert')).to eq(1)
    expect(Rails.cache.read(own_key)).to be_nil
    expect(Rails.cache.read(other_key)).to eq([[target.id, [:featured]]])

    get '/api/v2/suggestions', headers: read_headers(user.account)
    expect(response.parsed_body).to be_empty
    expect(Rails.cache.read(own_key)).to eq([])

    duplicate_labels = dismiss
    expect(response).to have_http_status(:ok)
    expect(duplicate_labels).not_to include('FollowRecommendationMuteQueries::Insert')
    expect(Rails.cache.read(own_key)).to eq([])

    get '/api/v2/suggestions', headers: read_headers(other)
    expect(response.parsed_body.pluck(:account).pluck(:id)).to eq([target.id.to_s])
  end

  context 'with a read-only token' do
    let(:scopes) { 'read:accounts' }

    it 'denies the request without inserting or invalidating the cache', :aggregate_failures do
      labels = dismiss

      expect(response).to have_http_status(:forbidden)
      expect(labels).not_to include('FollowRecommendationMuteQueries::Insert', 'FollowRecommendationMuteQueries::ValidatePair')
      expect(Rails.cache.read(own_key)).to eq([[target.id, [:featured]]])
    end
  end

  def read_headers(account)
    reader = Fabricate(:accessible_access_token, resource_owner_id: account.user.id, scopes: 'read:accounts')
    { 'Authorization' => "Bearer #{reader.token}" }
  end

  def dismiss
    events = capture_notifications('sql.qsql') { delete "/api/v1/suggestions/#{target.id}?unused=1", headers: headers }
    events.filter_map { |event| event.payload[:label] }
  end
end
