# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed profile followers authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  let(:profile) { Fabricate(:account) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'uses typed auth while retaining follower ID pagination and account serialization', :aggregate_failures do
    first_follower = Fabricate(:account)
    second_follower = Fabricate(:account)
    first_follower.follow!(profile)
    edge = second_follower.follow!(profile)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    get_followers("?limit=1&max_id=#{edge.id}")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([first_follower.id.to_s])
    expect(response.headers['Link']).to include('rel="next"', 'rel="prev"')
  end

  it 'keeps a hidden collection empty for a different account', :aggregate_failures do
    profile.update!(hide_collections: true)
    Fabricate(:account).follow!(profile)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    get_followers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to be_empty
  end

  def get_followers(query = '')
    url = "/api/v1/accounts/#{profile.id}/followers#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
