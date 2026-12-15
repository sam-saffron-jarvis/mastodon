# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Announcement dismissal', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  it 'dismisses the published announcement for the signed-in account', :aggregate_failures do
    announcement = Fabricate(:announcement)
    other = Fabricate(:account)

    dismiss(announcement)

    expect(response).to have_http_status(:ok)
    expect(response.body).to eq('{}')
    expect(AnnouncementMutes.muted?(account_id: user.account_id, announcement_id: announcement.id)).to be true
    expect(AnnouncementMutes.muted?(account_id: other.id, announcement_id: announcement.id)).to be false
  end

  it 'leaves unpublished announcements undisclosed and untouched', :aggregate_failures do
    announcement = Fabricate(:announcement, published: false, scheduled_at: 1.day.from_now)

    dismiss(announcement)

    expect(response).to have_http_status(:not_found)
    expect(AnnouncementMutes.muted?(account_id: user.account_id, announcement_id: announcement.id)).to be false
  end

  def dismiss(announcement)
    url = "/api/v1/announcements/#{announcement.id}/dismiss"
    request_headers = headers
    post url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
