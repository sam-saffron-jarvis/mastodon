# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native admin tag index' do
  include_context 'with API authentication', user_fabricator: :admin_user, oauth_scopes: 'admin:read'

  def read(path, params: {}, native: false)
    calls = []
    request_headers = headers.merge('Accept' => 'application/json')
    request_headers['X-Qsql-Native'] = '1' if native
    ActiveSupport::Notifications.subscribed(->(*, payload) { calls << payload.values_at(:endpoint, :path) }, 'native.web_client_read') do
      get "/api/v1/admin/#{path}", headers: request_headers, params:
    end
    [response.status, response.body, response.headers.slice('Link', 'Content-Type', 'Cache-Control', 'Vary'), calls]
  end

  it 'preserves tag history, relationships, and nullable moderation fields', :aggregate_failures do
    first = Fabricate(:tag, name: 'café', display_name: 'Café', reviewed_at: nil, usable: nil, listable: false, trendable: nil)
    second = Fabricate(:tag, trendable: false, usable: false, reviewed_at: 1.day.ago)
    first.history.add('visitor')
    TagFollow.insert_all!([{ tag_id: first.id, account_id: user.account_id }])
    FeaturedTag.insert_all!([{ tag_id: second.id, account_id: user.account_id }])

    [{ limit: 2 }, { min_id: first.id, limit: 1 }, { max_id: first.id }].each do |params|
      stock = read('tags', params:)
      expect(stock.first).to eq(200)
      expect(read('tags', params:, native: true)).to eq(stock.first(3) + [[[:admin_tags, :native]]])
    end
  end
end
