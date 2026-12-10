# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed account list memberships', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:lists'

  let(:target) { Fabricate(:account) }
  let(:list) { Fabricate(:list, account: user.account) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'includes pending memberships but only in the viewer’s lists', :aggregate_failures do
    FollowRequests.create!(account: user.account, target_account: target)
    list.accounts << target
    foreign = Fabricate(:list)
    foreign.account.follow!(target)
    foreign.accounts << target
    expect(ListQueries::MembershipTarget).to receive(:call).with(anything, id: target.id).once.and_call_original

    get_memberships

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([list.id.to_s])
  end

  it 'returns no memberships for a suspended target without looking up lists', :aggregate_failures do
    target.update!(suspended_at: Time.current)
    expect(ListQueries::MembershipTarget).to receive(:call).with(anything, id: target.id).once.and_call_original
    expect(ListQueries::OwnedWithMember).not_to receive(:call)

    get_memberships

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to be_empty
  end

  def get_memberships
    url = "/api/v1/accounts/#{target.id}/lists"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
