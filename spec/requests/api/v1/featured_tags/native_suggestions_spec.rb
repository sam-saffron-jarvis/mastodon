# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Featured tag suggestions authorization' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  it 'keeps suggestions scoped to the token owner, excluding their featured tags', :aggregate_failures do
    suggested = Fabricate(:tag)
    featured = Fabricate(:tag)
    foreign = Fabricate(:tag)
    other_account = Fabricate(:account)
    2.times do
      Fabricate(:status, account: user.account, tags: [suggested, featured])
      Fabricate(:status, account: other_account, tags: [foreign])
    end
    create_featured_tag(account: user.account, tag: featured)
    TagFollows.find_or_create!(account: user.account, tag: suggested)

    read_suggestions

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(id: suggested.id.to_s, following: true, featuring: false))
  end

  it 'ranks eligible recent usage instead of counting discarded posts or posts outside the window', :aggregate_failures do
    popular, repeated, stale, deleted = Fabricate.times(4, :tag)
    3.times { Fabricate(:status, account: user.account, tags: [popular]) }
    2.times do
      Fabricate(:status, account: user.account, tags: [repeated])
      Fabricate(:status, account: user.account, tags: [stale], created_at: (Tag::RECENT_STATUS_MAX_AGE + 1.day).ago)
      Fabricate(:status, account: user.account, tags: [deleted]).discard!
    end

    events = capture_notifications('sql.qsql') { read_suggestions('?limit=2') }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([popular.id.to_s, repeated.id.to_s])
    expect(events.count { |event| event.payload[:label] == 'TagDiscovery::Queries::RecentUsage[suggestions]' }).to eq(1)
  end

  it 'breaks equal-use ties by descending tag ID without applying index listability' do
    lower = Fabricate(:tag)
    higher = Fabricate(:tag, listable: false)
    2.times { Fabricate(:status, account: user.account, tags: [lower, higher]) }

    read_suggestions('?limit=2')

    expect(response.parsed_body.pluck(:id)).to eq([higher.id.to_s, lower.id.to_s])
  end

  context 'with a write-only scope' do
    let(:scopes) { 'write:accounts' }

    it 'rejects the token under the existing read scope requirement' do
      read_suggestions

      expect(response).to have_http_status(:forbidden)
    end
  end

  def read_suggestions(query = '')
    get "/api/v1/featured_tags/suggestions#{query}", headers: headers
  end
end
