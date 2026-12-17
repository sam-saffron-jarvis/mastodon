# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Bookmark request routing', type: :request do
  include_context 'with API authentication', oauth_scopes: 'write:bookmarks'

  let(:status) { Fabricate(:status) }
  let(:path) { "/api/v1/statuses/#{status.id}/bookmark" }

  it 'does not take the target ID from the query string or JSON body' do
    other = Fabricate(:status)

    post "#{path}?status_id=#{other.id}", headers:, params: { status_id: other.id }, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, bookmarked: true)
    expect(user.account.bookmarked?(status)).to be true
    expect(user.account.bookmarked?(other)).to be false
  end

  it 'does not write for the wrong HTTP method or an out-of-range target ID', :aggregate_failures do
    get path, headers: headers
    expect(response).to have_http_status(:not_found)
    post '/api/v1/statuses/9223372036854775808/bookmark', headers: headers
    expect(response).to have_http_status(:not_found)
    expect(BookmarkRepository.count_for_account(user.account.id)).to eq(0)
  end

  it 'uses the same validated operation for a bearer request with cookies and extra parameters' do
    post path, headers: headers.merge('Cookie' => 'unrelated=1'), params: { extra: 'present' }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, bookmarked: true)
    expect(user.account.bookmarked?(status)).to be true
  end
end
