# frozen_string_literal: true

require 'rails_helper'

# This file can also be run unchanged against the exact stock checkout. Use a
# different thread/connection for the committed update so the request's query
# cache and the Rack token object are not disturbed by the test.
RSpec.describe 'Bearer snapshot across request throttling', type: :request, use_transactional_tests: false do
  let(:throttle) { defined?(MastodonRequestThrottle) ? MastodonRequestThrottle : Rack::Attack }
  let(:user) { Fabricate(:user) }
  let(:application) { Fabricate(:application) }
  let(:clock) { Time.zone.parse('2026-12-08 00:00:12') }

  around do |example|
    if defined?(HomeTimelineDatabase)
      pools = HomeTimelineDatabase.instance_variable_get(:@pools)
      writer_config = HomeTimelineDatabase.instance_variable_get(:@writer_config)
      config = ApplicationRecord.connection_pool.db_config
      direct = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
      HomeTimelineDatabase.instance_variable_set(:@writer_config, config)
      HomeTimelineDatabase.instance_variable_set(:@pools, { writing: direct, reading: direct }.freeze)
    end
    example.run
  ensure
    if direct
      HomeTimelineDatabase.instance_variable_set(:@pools, pools)
      HomeTimelineDatabase.instance_variable_set(:@writer_config, writer_config)
      direct.disconnect!
    end
  end

  after do
    @account&.statuses&.delete_all
    Doorkeeper::AccessToken.where(id: @token&.id).delete_all
    Doorkeeper::Application.where(id: @application&.id).delete_all
    @user&.destroy!
    @account&.destroy! if @account&.persisted? && Account.exists?(@account.id)
  end

  it 'uses the throttled snapshot on Home, then sees revocation on the next request', :aggregate_failures do
    freeze_time(clock) do
      @user = user
      @account = user.account
      issue_token(owner_id: user.id, scopes: 'read:statuses')
      observe_revocation

      expect(token_read_events { get '/api/v1/timelines/home', headers: bearer_headers }).to eq(token_read_expected)

      expect(@revoked_between_phases).to be(true)
      expect(response).to have_http_status(:ok)
      expect(@token.reload.revoked_at).to eq(clock)

      get '/api/v1/timelines/home', headers: bearer_headers

      expect(response).to have_http_status(:unauthorized)
    end
  end

  it 'gives an ownerless token its usual response until the next request', :aggregate_failures do
    freeze_time(clock) do
      issue_token(owner_id: nil, scopes: 'write:statuses')
      observe_revocation

      expect(token_read_events do
        post '/api/v1/statuses', headers: bearer_headers, params: { status: 'No resource owner' }
      end).to eq(token_read_expected)

      expect(@revoked_between_phases).to be(true)
      expect(response).to have_http_status(:unprocessable_content)
      expect(@token.reload.revoked_at).to eq(clock)

      post '/api/v1/statuses', headers: bearer_headers, params: { status: 'Now revoked' }

      expect(response).to have_http_status(:unauthorized)
    end
  end

  it 'observes revocation on the same request when a write clears the query cache', :aggregate_failures do
    freeze_time(clock) do
      @user = user
      @account = user.account
      issue_token(owner_id: user.id, scopes: 'read:statuses')
      key = "throttle_per_token_api:#{@token.id}"
      id = @token.id
      at = clock
      allow(throttle.cache).to receive(:count).and_wrap_original do |count, discriminator, period|
        count.call(discriminator, period).tap do
          next if discriminator != key || @revoked_between_phases

          @revoked_between_phases = Doorkeeper::AccessToken.where(id:).update_all(revoked_at: at) == 1
        end
      end

      get '/api/v1/timelines/home', headers: bearer_headers

      expect(@revoked_between_phases).to be(true)
      expect(response).to have_http_status(:unauthorized)
    end
  end

  it 'denies an owner suspended after throttle classification', :aggregate_failures do
    freeze_time(clock) do
      @user = user
      @account = user.account
      issue_token(owner_id: user.id, scopes: 'read:statuses')
      account_id = @account.id
      at = clock
      interpose_after_throttle { Account.where(id: account_id).update_all(suspended_at: at) }

      get '/api/v1/timelines/home', headers: bearer_headers

      expect(@revoked_between_phases).to be(true)
      expect(response).to have_http_status(:forbidden)
    end
  end

  it 'still uses the application name committed after throttling for a new status', :aggregate_failures do
    freeze_time(clock) do
      @user = user
      @account = user.account
      issue_token(owner_id: user.id, scopes: 'write:statuses')
      application_id = @application.id
      interpose_after_throttle { Doorkeeper::Application.where(id: application_id).update_all(name: 'Updated at the controller boundary') }

      post '/api/v1/statuses', headers: bearer_headers, params: { status: 'Observe the current application name' }

      expect(@revoked_between_phases).to be(true)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:application]).to include(name: 'Updated at the controller boundary')
    end
  end

  it 'does not serialize the private snapshot credential or row', :aggregate_failures do
    skip 'stock does not store a native snapshot' unless defined?(MastodonRequestThrottle)

    freeze_time(clock) do
      @user = user
      @account = user.account
      issue_token(owner_id: user.id, scopes: 'read:statuses')
      captured = nil
      allow(NativeApiAuth).to receive(:capture_request_token).and_wrap_original do |resolve, request, credential|
        resolve.call(request, credential).tap { |snapshot| captured = snapshot if snapshot&.id == @token.id }
      end

      get '/api/v1/timelines/home', headers: bearer_headers

      expect(response).to have_http_status(:ok)
      expect(captured).to be_present
      expect(captured.inspect).not_to include(@token.token)
      expect({ snapshot: captured }.to_json).not_to include(@token.token, user.email)
    end
  end

  it 'does not repeat an unknown token read', :aggregate_failures do
    headers = { 'Authorization' => 'Bearer stock-comparator-absent', 'Accept' => 'application/json' }

    expect(token_read_events { get '/api/v1/timelines/home', headers: }).to eq(token_read_expected)
    expect(response).to have_http_status(:unauthorized)
  end

  private

  def token_read_events(&block)
    capture_notifications(/\Asql\.(?:qsql|active_record)\z/, &block).filter_map do |event|
      if %w(NativeApiAuthQueries::Lookup NativeApiAuthQueries::RequestToken).include?(event.payload[:label])
        :typed
      elsif event.payload[:sql].match?(/\ASELECT .* FROM "oauth_access_tokens"/m)
        event.payload[:cached] ? :cached : :database
      end
    end
  end

  def token_read_expected
    defined?(MastodonRequestThrottle) ? [:typed] : %i(database cached)
  end

  def issue_token(owner_id:, scopes:)
    @application = application
    @token = Fabricate(:access_token, application:, resource_owner_id: owner_id, scopes:, last_used_at: clock)
    Doorkeeper::AccessToken.connection_pool.release_connection
  end

  def bearer_headers
    { 'Authorization' => "Bearer #{@token.token}", 'Accept' => 'application/json' }
  end

  def observe_revocation
    id = @token.id
    at = clock
    interpose_after_throttle { Doorkeeper::AccessToken.where(id:).update_all(revoked_at: at) }
  end

  def interpose_after_throttle(&mutation)
    key = "throttle_per_token_api:#{@token.id}"
    allow(throttle.cache).to receive(:count).and_wrap_original do |count, discriminator, period|
      count.call(discriminator, period).tap do
        next if discriminator != key || @revoked_between_phases

        changed = Thread.new do
          ApplicationRecord.with_connection(prevent_permanent_checkout: true, &mutation)
        end.value
        raise 'interposed change did not update the test record' unless changed == 1

        @revoked_between_phases = true
      end
    end
  end
end
