# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Favourite authorization and rendering', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:favourites'

  let(:status) { Fabricate(:status) }
  let(:path) { "/api/v1/statuses/#{status.id}/favourite" }

  it 'checks hidden status visibility before rejecting an insufficient scope', :aggregate_failures do
    status.account.block!(user.account)
    token.update!(scopes: 'read')

    request_favourite

    expect(response).to have_http_status(:not_found)
    expect_no_favourite
  end

  it 'rejects an insufficient scope on a visible status without touching its favourite', :aggregate_failures do
    existing = Fabricate(:favourite, account: user.account, status: status)
    token.update!(scopes: 'read')

    request_favourite

    expect(response).to have_http_status(:forbidden)
    expect(favourite.id).to eq(existing.id)
    expect(LocalNotificationWorker.jobs).to be_empty
  end

  it 'denies a repeat if the viewer has since blocked the author', :aggregate_failures do
    existing = Fabricate(:favourite, account: user.account, status: status)
    user.account.block!(status.account)

    request_favourite

    expect(response).to have_http_status(:forbidden)
    expect(favourite.id).to eq(existing.id)
    expect(LocalNotificationWorker.jobs).to be_empty
  end

  it 'denies a credential-free request without creating a favourite', :aggregate_failures do
    request_favourite(authorization: {})

    expect(response).to have_http_status(:unauthorized)
    expect_no_favourite
  end

  it 'does not let an application token substitute for a user on a visible status', :aggregate_failures do
    token.update!(resource_owner_id: nil)

    request_favourite

    expect(response).to have_http_status(:unprocessable_content)
    expect_no_favourite
  end

  it 'does not reveal a hidden status to an ownerless token', :aggregate_failures do
    StatusFixture.write_row(status, visibility: :private)
    token.update!(resource_owner_id: nil)

    request_favourite

    expect(response).to have_http_status(:not_found)
    expect_no_favourite
  end

  it 'allows an owner to favourite a private status and does not drop visible associations', :aggregate_failures do
    owner_status = Fabricate(:status, account: user.account, visibility: :private)
    visible = Fabricate(:mention, status: owner_status)
    Fabricate(:mention, status: owner_status, silent: true)

    request_favourite(url: "/api/v1/statuses/#{owner_status.id}/favourite")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(visibility: 'private', favourited: true, favourites_count: 1,
                                            mentions: [a_hash_including(id: visible.account_id.to_s)])
  end

  it 'retains the canonical missing-status response', :aggregate_failures do
    request_favourite(url: '/api/v1/statuses/1/favourite')

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to include(:error)
    expect(LocalNotificationWorker.jobs).to be_empty
  end

  it 'does not retry a missed kept-status lookup if the target is restored afterward', :aggregate_failures do
    StatusFixture.write_row(status, deleted_at: Time.current)
    id = status.id
    after_status_lookup { StatusFixture.write_row(Status.find_including_discarded!(id), deleted_at: nil) }

    request_favourite

    expect(response).to have_http_status(:not_found)
    expect(Status.find(id)).to have_attributes(id: id)
    expect_no_favourite
  end

  it 'authorizes the concealment snapshot if a private status is made public after lookup', :aggregate_failures do
    StatusFixture.write_row(status, visibility: :private)
    id = status.id
    after_status_lookup { StatusFixture.write_row(Status.find(id), visibility: :public) }

    request_favourite

    expect(response).to have_http_status(:not_found)
    expect(status.reload).to be_public_visibility
    expect_no_favourite
  end

  it 'returns the scope error for a status seen public before it was concealed', :aggregate_failures do
    token.update!(scopes: 'read')
    id = status.id
    after_status_lookup { StatusFixture.write_row(Status.find(id), visibility: :private) }

    request_favourite

    expect(response).to have_http_status(:forbidden)
    expect(status.reload).to be_private_visibility
    expect_no_favourite
  end

  it 'observes author suspension committed after the kept status was read', :aggregate_failures do
    author_id = status.account_id
    after_status_lookup { AccountInterposition.suspend(author_id) }

    request_favourite

    expect(response).to have_http_status(:not_found)
    expect(Account.find(author_id)).to be_suspended
    expect_no_favourite
  end

  it 'rejects a suspended owner before writing', :aggregate_failures do
    user.account.update_column(:suspended_at, Time.current)

    request_favourite

    expect(response).to have_http_status(:forbidden)
    expect_no_favourite
  end

  it 'observes the current token credentials after a revocation between requests', :aggregate_failures do
    request_favourite
    expect(response).to have_http_status(:ok)

    on_separate_database_connection(ApplicationRecord) { Doorkeeper::AccessToken.find(token.id).update!(revoked_at: Time.current) }

    request_favourite

    expect(response).to have_http_status(:unauthorized)
    expect(status.reload.favourites_count).to eq(1)
    expect(LocalNotificationWorker.jobs.size).to eq(1)
  end

  it 'does not authorize a favourite when the bearer is revoked after throttle classification', :aggregate_failures do
    token_id = token.id
    after_token_throttle do
      ApplicationRecord.with_connection do |connection|
        connection.raw_connection.exec_params('UPDATE oauth_access_tokens SET revoked_at = $1 WHERE id = $2', [Time.current, token_id]).cmd_tuples
      end
    end

    request_favourite

    expect(response).to have_http_status(:unauthorized)
    expect(token.reload.revoked_at).to be_present
    expect_no_favourite
  end

  it 'does not authorize with the throttled token if the controller receives a different bearer', :aggregate_failures do
    key = "throttle_per_token_api:#{token.id}"
    changed = false
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, discriminator, period|
      count.call(discriminator, period).tap { changed = true if discriminator == key }
    end
    # Rack classified the request using its first credential. Supply the new
    # header at the controller extraction checkpoint of the real auth path.
    allow(Doorkeeper::OAuth::Token).to receive(:from_request).and_wrap_original do |extract, request, *methods|
      request.set_header('HTTP_AUTHORIZATION', 'Bearer missing-favourite-token') if changed && request.is_a?(ActionDispatch::Request)
      extract.call(request, *methods)
    end

    request_favourite

    expect(changed).to be(true)
    expect(response).to have_http_status(:unauthorized)
    expect_no_favourite
  end

  it 'reads a suspended owner even if the account changed after throttle classification', :aggregate_failures do
    owner_id = user.account_id
    after_token_throttle { AccountInterposition.suspend(owner_id) }

    request_favourite

    expect(response).to have_http_status(:forbidden)
    expect(Account.find(owner_id)).to be_suspended
    expect_no_favourite
  end

  it 'uses author role, preferences, follower policy and status associations in the response', :aggregate_failures do
    role = Fabricate(:user_role, highlighted: true)
    status.account.user.update!(role: role, settings_attributes: { 'show_application' => false, 'noindex' => true })
    status.account.update!(locked: true, discoverable: true)
    user.account.follow!(status.account)
    status.assign_attributes(application: Fabricate(:application), quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:followers] << 16)
    status.save!
    status.add_tag(Fabricate(:tag, name: 'favourite'))
    Fabricate(:mention, account: user.account, status: status, silent: true)

    request_favourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).not_to have_key(:application)
    expect(response.parsed_body).not_to have_key(:pinned)
    expect(response.parsed_body).to include(
      visibility: 'public', favourited: true, mentions: [], tags: [a_hash_including(name: 'favourite')],
      quote_approval: a_hash_including(current_user: 'automatic'),
      account: a_hash_including(id: status.account_id.to_s, noindex: true, roles: [a_hash_including(id: role.id.to_s)],
                                feature_approval: a_hash_including(current_user: 'automatic'))
    )
  end

  it 'renders current flags and counters if the favourite is removed after creation effects', :aggregate_failures do
    allow(ActivityTracker).to receive(:increment).and_call_original
    expect(ActivityTracker).to receive(:increment).with('activity:interactions').and_wrap_original do |increment, key|
      increment.call(key)
      on_separate_database_connection(ApplicationRecord) { FavouriteRepository.destroy(favourite, status: Status.find(status.id)) }
    end

    request_favourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
  end

  it 'does not recreate a hit removed after the raw-key lookup and renders live flags', :aggregate_failures do
    entry = Fabricate(:favourite, account: user.account, status: status)
    expect(FavouriteRepository).to receive(:find).with(account_id: user.account_id, status_id: status.id).once.and_wrap_original do |find, **binds|
      find.call(**binds).tap do
        on_separate_database_connection(ApplicationRecord) { FavouriteRepository.destroy(entry, status: Status.find(status.id)) }
      end
    end
    expect(Favourites::Queries::Insert).not_to receive(:call)

    request_favourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
    expect(LocalNotificationWorker.jobs).to be_empty
  end

  def request_favourite(url: path, authorization: headers)
    post url, headers: authorization
  end

  def favourite
    FavouriteRepository.find(account_id: user.account_id, status_id: status.id)
  end

  def expect_no_favourite
    expect(favourite).to be_nil
    expect(LocalNotificationWorker.jobs).to be_empty
  end

  def after_status_lookup(&mutation)
    allow(Status).to receive(:find).and_call_original
    expect(Status).to receive(:find).with(status.id.to_s).once.and_wrap_original do |find, id|
      find.call(id)
    ensure
      result = on_separate_database_connection(ApplicationRecord, &mutation)
      expect(result).to eq(true).or eq(1)
    end
  end

  def after_token_throttle(&mutation)
    key = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, discriminator, period|
      count.call(discriminator, period).tap do
        next unless discriminator == key

        expect(on_separate_database_connection(ApplicationRecord, &mutation)).to eq(1)
      end
    end
  end
end
