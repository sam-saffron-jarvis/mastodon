# frozen_string_literal: true

# Middleware and counter behavior adapted from Rack::Attack 6.8.0:
# https://github.com/rack/rack-attack/tree/v6.8.0/lib/rack/attack
#
# The MIT License
#
# Copyright (c) 2016 Kickstarter, PBC
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in
# all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
# THE SOFTWARE.

require 'delegate'
require 'ipaddr'
require 'rack'

class MastodonRequestThrottle
  class Error < StandardError; end
  class MissingStoreError < Error; end
  class MisconfiguredStoreError < Error; end
  class IncompatibleStoreError < Error; end

  class Cache
    # Rails' Redis cache increments a raw integer; normal reads and writes
    # serialize cache entries instead. Keep using Rails.cache for its key
    # namespace, connection pool, and failure behavior.
    class RedisCacheStore < SimpleDelegator
      def read(name, options = {})
        super(name, options.merge(raw: true))
      end

      def write(name, value, options = {})
        super(name, value, options.merge(raw: true))
      end

      def delete_matched(matcher)
        super(matcher.source)
      end
    end
    private_constant :RedisCacheStore

    attr_accessor :prefix
    attr_reader :store, :last_epoch_time

    def initialize(store: Rails.cache)
      self.store = store
      @prefix = 'rack::attack'
    end

    def store=(store)
      @store = store.class.name == 'ActiveSupport::Cache::RedisCacheStore' ? RedisCacheStore.new(store) : store
    end

    def count(unprefixed_key, period)
      key, expires_in = key_and_expiry(unprefixed_key, period)
      require_store_method!(:increment)
      count = store.increment(key, 1, expires_in: expires_in)

      if count.nil?
        require_store_method!(:write)
        store.write(key, 1, expires_in: expires_in)
      end

      count || 1
    end

    def read(unprefixed_key)
      require_store_method!(:read)
      store.read("#{prefix}:#{unprefixed_key}")
    end

    def write(unprefixed_key, value, expires_in)
      store.write("#{prefix}:#{unprefixed_key}", value, expires_in: expires_in)
    end

    def reset_count(unprefixed_key, period)
      key, = key_and_expiry(unprefixed_key, period)
      store.delete(key)
    end

    def delete(unprefixed_key)
      store.delete("#{prefix}:#{unprefixed_key}")
    end

    def reset!
      unless store.respond_to?(:delete_matched)
        raise IncompatibleStoreError, "Configured store #{store.class.name} doesn't respond to #delete_matched method"
      end

      store.delete_matched(/#{prefix}*/)
    end

    private

    def key_and_expiry(unprefixed_key, period)
      @last_epoch_time = Time.now.to_i
      # The extra second is the same boundary grace period as Rack::Attack.
      expires_in = (period - (@last_epoch_time % period) + 1).to_i
      ["#{prefix}:#{(@last_epoch_time / period).to_i}:#{unprefixed_key}", expires_in]
    end

    def require_store_method!(method_name)
      raise MissingStoreError if store.nil?
      return if store.respond_to?(method_name)

      raise MisconfiguredStoreError, "Configured store #{store.class.name} doesn't respond to ##{method_name} method"
    end
  end

  class Request < Rack::Request
    def initialize(env, original_path_info = env['PATH_INFO'])
      super(env)
      @path_was_normalized = true if original_path_info != env['PATH_INFO']
    end

    def authenticated_token
      return @authenticated_token if defined?(@authenticated_token)

      request = Doorkeeper::Grape::AuthorizationDecorator.new(self)
      follow_requests = NativeApiAuth.follow_requests_request?(self)
      if (follow_requests || native_discriminator_request?) && NativeApiAuth.supported_configuration? && NativeApiAuth.supported_connection?(load_application: false)
        credential = Doorkeeper::OAuth::Token.from_request(request, *NativeApiAuth::TOKEN_METHODS)
        return @authenticated_token = nil if credential.nil? && !follow_requests
        if NativeApiAuth.supported_token?(credential)
          # Keep the older follow read-only experiment on its independent lookup.
          snapshot = NativeApiAuth.capture_request_token(self, credential) if !@native_follow_discriminator || ENV['QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT'] == '1'
          return @authenticated_token = snapshot if snapshot
          # When no token snapshot can be shared, preserve the stock cached
          # bearer lookup on this endpoint rather than adding a separate read.
          return @authenticated_token = NativeApiAuth.discriminator(credential) unless follow_requests
        end
      end

      # These default lanes require a shareable snapshot. Do not add an
      # independent discriminator read when the snapshot is unavailable.
      if !defined?(@path_was_normalized) && NativeApiAuth.default_follow_request?(self)
        credential = Doorkeeper::OAuth::Token.from_request(request, *NativeApiAuth::TOKEN_METHODS)
        if NativeApiAuth.supported_token?(credential) && (snapshot = NativeApiAuth.capture_request_token(self, credential, path: path_info))
          return @authenticated_token = snapshot
        end
      elsif NativeApiAuth.bookmark_creation_request?(self)
        credential = Doorkeeper::OAuth::Token.from_request(request, *NativeApiAuth::TOKEN_METHODS)
        if NativeApiAuth.supported_token?(credential)
          snapshot = NativeApiAuth.capture_request_token(self, credential)
          return @authenticated_token = snapshot if snapshot
        end
      elsif !defined?(@path_was_normalized) && NativeApiAuth.suggestions_request?(self)
        credential = Doorkeeper::OAuth::Token.from_request(request, *NativeApiAuth::TOKEN_METHODS)
        if NativeApiAuth.supported_token?(credential) && (snapshot = NativeApiAuth.capture_request_token(self, credential, path: path_info))
          return @authenticated_token = snapshot
        end
      elsif !defined?(@path_was_normalized) && (native_status_write_request? || NativeAccountActionAuth.request?(self) || NativeConversationRead.request?(self) || NativeNotificationDismiss.request_id(self) || NativeNotificationRequest.write_request_id(self) || NativeNotificationRequest.show_request_id(self) || NativeGroupNotificationDismiss.request_key(self) || NativeListEditor.request?(self) || NativeListAccounts.add_request_id(self) || NativeListAccounts.remove_request_id(self) || NativePollVote.request?(self) || NativeFilterStatus.request?(self) || NativeFilterCreation.request?(self) || NativeApiAuth.follow_request_write_request?(self) || NativeApiAuth.announcement_dismiss_request?(self) || NativeApiAuth.suggestion_dismiss_request?(self) || NativeApiAuth.announcement_reaction_request?(self) || NativeApiAuth.notification_clear_request?(self))
        credential = Doorkeeper::OAuth::Token.from_request(request, *NativeApiAuth::TOKEN_METHODS)
        if NativeApiAuth.supported_token?(credential) && (snapshot = NativeApiAuth.capture_request_token(self, credential, path: path_info))
          return @authenticated_token = snapshot
        end
      elsif !defined?(@path_was_normalized) && (NativeApiAuth.announcements_request?(self) || NativeBookmarkPage.request?(self) || NativeStatusShow.request_id(self) || NativeFamiliarFollowers.scalar_request?(self) || NativeNotificationPolicy.browser_request?(self) || NativeApiAuth.followed_tags_request?(self) || NativeApiAuth.lists_index_request?(self) || NativeApiAuth.list_member_request?(self) || NativeApiAuth.filters_index_request?(self) || NativeApiAuth.poll_show_request?(self) || NativeApiAuth.status_detail_request?(self) || NativeApiAuth.account_lookup_request?(self) || NativeApiAuth.search_request?(self) || NativeApiAuth.account_safety_index_request?(self) || NativeApiAuth.favourites_index_request?(self) || NativeApiAuth.trending_tags_request?(self) || NativeApiAuth.trending_links_request?(self) || NativeApiAuth.directory_request?(self) || NativeApiAuth.profile_read_request?(self) || NativeApiAuth.featured_tag_suggestions_request?(self) || NativeApiAuth.notifications_marker_request?(self) || NativeAccountFeaturedTags.direct_request?(self) || NativeApiAuth.tag_show_request?(self) || NativeApiAuth.translation_languages_request?(self) || NativeApiAuth.instance_request?(self) || NativeApiAuth.grouped_unread_request?(self) || NativeConversationIndex.request?(self) || NativeNotificationRequest.index_request?(self) || NativeListTimeline.request_id(self) || NativeListAccounts.request_id(self) || NativeAccountLists.request_id(self) || NativeProfileConnections.request?(self) || NativeStatusInteractionAccounts.request?(self))
        credential = Doorkeeper::OAuth::Token.from_request(request, *NativeApiAuth::TOKEN_METHODS)
        if NativeApiAuth.supported_token?(credential) && (snapshot = NativeApiAuth.capture_request_token(self, credential, path: path_info))
          return @authenticated_token = snapshot
        end
      end

      @authenticated_token = Doorkeeper::OAuth::Token.authenticate(request, *Doorkeeper.configuration.access_token_methods)
    end

    def native_status_write_request?
      return false unless post? && @env['PATH_INFO']&.start_with?('/api/v1/statuses/')

      NativeApiAuth.favourite_creation_request?(self) || NativeApiAuth.reblog_auth_request?(self) ||
        NativeUnfavouriteReads.request_id(self) || NativeUnbookmarkReads.request?(self) || NativeStatusMute.request_id(self) || NativeApiAuth.status_pin_request?(self)
    end
    private :native_status_write_request?

    def native_discriminator_request?
      NativeApiAuth.home_request?(self) || NativeApiAuth.grouped_notifications_request?(self) ||
        NativeApiAuth.context_request?(self) ||
        (NativeApiAuth.account_show_request?(self) && NativeApiAuth.account_show_connection?) ||
        NativeApiAuth.account_statuses_request?(self) ||
        NativeApiAuth.public_timeline_request?(self) || NativeApiAuth.tag_timeline_request?(self) || NativeApiAuth.status_creation_request?(self) ||
        (NativeApiAuth.account_relationships_request?(self) && NativeApiAuth.account_relationships_connection?) || (post? && native_follow_discriminator_request?)
    end
    private :native_discriminator_request?

    def native_follow_discriminator_request?
      @native_follow_discriminator = NativeApiAuth.account_follow_request?(self)
    end
    private :native_follow_discriminator_request?

    def remote_ip
      @remote_ip ||= (@env['action_dispatch.remote_ip'] || ip).to_s
    end

    def throttleable_remote_ip
      @throttleable_remote_ip ||= begin
        ip = IPAddr.new(remote_ip)

        if ip.ipv6?
          ip.mask(64)
        else
          ip
        end
      end.to_s
    end

    def authenticated_user_id
      authenticated_token&.resource_owner_id
    end

    def authenticated_token_id
      authenticated_token&.id
    end

    def warden_user_id
      @env['warden']&.user&.id
    end

    def unauthenticated?
      !authenticated_user_id
    end

    def api_request?
      # Rack's path joins SCRIPT_NAME and PATH_INFO even for a root mount.
      (script_name.empty? ? path_info : path).start_with?('/api')
    end

    def path_matches?(other_path)
      /\A#{Regexp.escape(other_path)}(\..*)?\z/ =~ path
    end

    def web_request?
      !api_request?
    end

    def paging_request?
      params['page'].present? || params['min_id'].present? || params['max_id'].present? || params['since_id'].present?
    end

    def normalized_email
      CanonicalEmailBlock.canonicalize_email(params.dig('user', 'email')) if params.dig('user', 'email').present?
    end
  end

  Throttle = Data.define(:name, :limit, :period, :discriminator) do
    def matched_by?(request)
      value = discriminator.call(request)
      return false unless value

      value = value.to_s.strip.downcase
      current_period = period.respond_to?(:call) ? period.call(request) : period
      current_limit = limit.respond_to?(:call) ? limit.call(request) : limit
      cache = MastodonRequestThrottle.cache
      count = cache.count("#{name}:#{value}", current_period)
      data = { discriminator: value, count: count, period: current_period, limit: current_limit, epoch_time: cache.last_epoch_time }

      env = request.env
      (env['rack.attack.throttle_data'] ||= {})[name] = data
      return false unless count > current_limit

      env['rack.attack.matched'] = name
      env['rack.attack.match_discriminator'] = value
      env['rack.attack.match_type'] = :throttle
      env['rack.attack.match_data'] = data
      MastodonRequestThrottle.instrument(request)
      true
    end
  end
  private_constant :Throttle

  class << self
    attr_accessor :enabled, :throttled_responder, :blocklisted_responder
    attr_reader :blocklists, :throttles

    def cache
      @cache ||= Cache.new
    end

    def reset!
      cache.reset!
    end

    def blocklist(name, &block)
      blocklists[name] = block
    end

    def throttle(name, limit:, period:, &block)
      throttles[name] = Throttle.new(name, limit, period.respond_to?(:call) ? period : period.to_i, block)
    end

    def instrument(request)
      ActiveSupport::Notifications.instrument("#{request.env['rack.attack.match_type']}.rack_attack", request: request)
      ActiveSupport::Notifications.instrument('rack.attack', request: request)
    end
  end

  @enabled = true
  @blocklists = {}
  @throttles = {}
  @blocklisted_responder = ->(_request) { [403, { 'content-type' => 'text/plain' }, ["Forbidden\n"]] }
  @throttled_responder = ->(_request) { [429, { 'content-type' => 'text/plain' }, ["Retry later\n"]] }

  def initialize(app)
    @app = app
  end

  def call(env)
    return @app.call(env) if !self.class.enabled || env['rack.attack.called']

    env['rack.attack.called'] = true
    original_path_info = env['PATH_INFO']
    env['PATH_INFO'] = ActionDispatch::Journey::Router::Utils.normalize_path(original_path_info)
    request = Request.new(env, original_path_info)

    if blocklisted?(request)
      self.class.blocklisted_responder.call(request)
    elsif self.class.throttles.any? { |_name, rule| rule.matched_by?(request) }
      self.class.throttled_responder.call(request)
    else
      @app.call(env)
    end
  end

  private

  def blocklisted?(request)
    self.class.blocklists.any? do |name, rule|
      next false unless rule.call(request)

      request.env['rack.attack.matched'] = name
      request.env['rack.attack.match_type'] = :blocklist
      self.class.instrument(request)
      true
    end
  end
end
