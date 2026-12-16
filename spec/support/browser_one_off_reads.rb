# frozen_string_literal: true

RSpec.shared_context 'with direct browser index reads' do
  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    user.update!(current_sign_in_at: Time.current)
    token.update!(last_used_at: Time.current)
    UserRole.everyone
    # Match production's preloaded metadata; setup is outside the observation.
    [Doorkeeper::AccessToken, User, Account, UserRole, WebauthnCredential].each(&:attribute_types)

    allow(NativeApiAuth).to receive(browser_gate).and_wrap_original do |predicate, request|
      !@stock_browser_read && predicate.call(request)
    end
  end

  def browser_read(path = browser_path, stock: false, request_headers: headers, release: true)
    @stock_browser_read = stock
    ApplicationRecord.connection_pool.release_connection if release
    get path, headers: request_headers
    [response.status, response.media_type, response.headers['Cache-Control'], response.headers['Vary'], response.headers['ETag'], response.parsed_body]
  ensure
    @stock_browser_read = false
  end

  def browser_read_events(&block)
    capture_notifications(/\A(?:sql\.(?:active_record|qsql(?:\.(?:setting|entity_cache))?)|instantiation\.active_record)\z/, &block)
  end

  def qsql_labels(events)
    events.filter_map { |event| event.payload[:label] if event.name == 'sql.qsql' }
  end

  def observe_browser_read
    checkouts = []
    recording = true
    allow(ApplicationRecord.connection_pool).to receive(:checkout).and_wrap_original do |checkout, *args|
      checkouts << caller_locations(1, 1).first if recording
      checkout.call(*args)
    end

    [browser_read_events { yield }, checkouts]
  ensure
    recording = false
  end

  def revoke_after_rack_authentication
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        next unless key == bucket && token.revoked_at.nil?

        ApplicationRecord.connection_pool.with_connection(prevent_permanent_checkout: true) do
          token.update_column(:revoked_at, Time.current)
        end
      end
    end
  end
end
