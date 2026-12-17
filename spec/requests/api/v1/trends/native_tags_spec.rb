# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed trending tag authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    Setting.trends = true
    UserRole.everyone
  end

  it 'preserves the signed-in follow marker and approved-only ranking', :aggregate_failures do
    tag = Fabricate(:tag)
    unapproved = Fabricate(:tag)
    TagTrend.create!(tag: tag, language: 'en', allowed: true, score: 1)
    TagTrend.create!(tag: unapproved, language: 'en', allowed: false, score: 2)
    create_tag_follow(account: user.account, tag: tag)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    get_trending_tags('/api/v1/trends/tags?limit=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(id: tag.id.to_s, following: true))
    expect(response).to have_http_link_header(api_v1_trends_tags_url(limit: 1, offset: 1)).for(rel: 'next')
    expect(response.headers['Deprecation']).to be_nil
  end

  it 'leaves the deprecated alias on the existing path', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    get_trending_tags('/api/v1/trends')

    expect(response).to have_http_status(:ok)
    expect(response.headers['Deprecation']).to be_present
  end

  def get_trending_tags(path)
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
