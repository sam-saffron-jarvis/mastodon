# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed suggestion dismissal', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'dismisses a suggestion for the bearer owner and evicts their recommendations', :aggregate_failures do
    target = Fabricate(:account)
    other = Fabricate(:account)
    own_key = "follow_recommendations/#{user.account_id}"
    other_key = "follow_recommendations/#{other.id}"
    Rails.cache.write(own_key, [target.id])
    Rails.cache.write(other_key, [target.id])
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original
    expect(FollowRecommendationMutes).to receive(:dismiss).with(account_id: user.account_id, target_account_id: target.id.to_s).once.and_call_original

    dismiss(target)

    expect(response).to have_http_status(:ok)
    expect(response.body).to eq('{}')
    expect(Rails.cache.read(own_key)).to be_nil
    expect(Rails.cache.read(other_key)).to eq([target.id])
  ensure
    Rails.cache.delete(own_key) if own_key
    Rails.cache.delete(other_key) if other_key
  end

  it 'keeps query-bearing requests on the stock authorization path' do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    dismiss(Fabricate(:account), '?unused=1')

    expect(response).to have_http_status(:ok)
  end

  def dismiss(account, query = '')
    path = "/api/v1/suggestions/#{account.id}#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    delete path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
