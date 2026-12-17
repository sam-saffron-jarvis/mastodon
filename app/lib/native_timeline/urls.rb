# frozen_string_literal: true

module NativeTimeline
  # Use the real route set and URL defaults to construct absolute templates.
  # Keep the stock helpers for values outside the validated segment shapes.
  class Urls
    USER = 'QsqlBootUsername'
    ID = 135_792_468
    OTHER_ID = 246_801_357
    SAFE_USERNAME = /\A[a-z0-9_]+\z/i
    SAFE_SHORTCODE = /\A[a-z0-9_-]+\z/i

    Template = Data.define(:prefix, :middle, :suffix) do
      def call(first, second = nil)
        second.nil? ? "#{prefix}#{first}#{middle}" : "#{prefix}#{first}#{middle}#{second}#{suffix}"
      end
    end

    def self.compile!
      @instance = new(ActivityPub::TagManager.instance)
    end

    def self.instance
      @instance || compile!
    end

    def initialize(routes)
      @routes = routes
      @short_account = template(:short_account_url, [USER], ['qsql_other_user'])
      @username_account = template(:account_url, [USER], ['qsql_other_user'])
      @numeric_account = template(:ap_account_url, [ID], [-99])
      @short_status = template(:short_account_status_url, [USER, ID], ['qsql_other_user', 12])
      @username_status = template(:account_status_url, [USER, ID], ['qsql_other_user', 12])
      @username_activity = template(:activity_account_status_url, [USER, ID], ['qsql_other_user', 12])
      @numeric_status = template(:ap_account_status_url, [ID, OTHER_ID], [-99, 12])
      @numeric_activity = template(:activity_ap_account_status_url, [ID, OTHER_ID], [-99, 12])
      @tag = template(:tag_url, [USER], ['日本語 +&'], escape: true)
      @medium = template(:medium_url, [USER], ['different_Code-9'])
      @proxy_original = template(:media_proxy_url, [ID], [12], tail: [:original])
      @proxy_small = template(:media_proxy_url, [ID], [12], tail: [:small])
      @actor_url = routes.about_more_url(instance_actor: true).freeze
      @actor_uri = routes.instance_actor_url.freeze
    end

    def account_url(account)
      return remote_url(account) unless account.local?
      return @actor_url if account.instance_actor?
      return @short_account.call(account.username) if SAFE_USERNAME.match?(account.username)

      @routes.url_for(account)
    end

    def account_uri(account)
      return account.uri unless account.local?
      return @actor_uri if account.instance_actor?
      return @numeric_account.call(account.id) if account.numeric_ap_id?
      return @username_account.call(account.username) if SAFE_USERNAME.match?(account.username)

      @routes.uri_for(account)
    end

    def status_url(status)
      return remote_url(status) unless status.local?

      username = status.account.username
      return @routes.url_for(status) unless SAFE_USERNAME.match?(username)

      (status.reblog? ? @username_activity : @short_status).call(username, status.id)
    end

    def status_uri(status)
      return status.uri unless status.local?

      account = status.account
      if account.numeric_ap_id?
        (status.reblog? ? @numeric_activity : @numeric_status).call(account.id, status.id)
      elsif SAFE_USERNAME.match?(account.username)
        (status.reblog? ? @username_activity : @username_status).call(account.username, status.id)
      else
        @routes.uri_for(status)
      end
    end

    def tag_url(name)
      return @routes.tag_url(name) if name.empty?

      @tag.call(escape_segment(name))
    end

    def medium_url(shortcode)
      SAFE_SHORTCODE.match?(shortcode) ? @medium.call(shortcode) : @routes.medium_url(shortcode)
    end

    def media_proxy_url(id, style)
      case style
      when :original then @proxy_original.call(id)
      when :small then @proxy_small.call(id)
      else @routes.media_proxy_url(id, style)
      end
    end

    private

    def template(helper, markers, sample, escape: false, tail: [])
      parts = @routes.public_send(helper, *markers, *tail).split(Regexp.union(markers.map(&:to_s)), -1)
      candidate = Template.new(*parts.map(&:freeze), *Array.new(3 - parts.length)) if parts.length == markers.length + 1
      values = escape ? sample.map { |value| escape_segment(value) } : sample
      raise "Native timeline URL template disagrees with #{helper}" unless candidate && candidate.call(*values) == @routes.public_send(helper, *sample, *tail)

      candidate
    end

    def escape_segment(value)
      ActionDispatch::Journey::Router::Utils.escape_segment(value)
    end

    def remote_url(target)
      url = target.url
      url if url&.start_with?('http://', 'https://')
    end
  end
end
