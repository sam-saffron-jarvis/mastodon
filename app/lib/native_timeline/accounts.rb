# frozen_string_literal: true

module NativeTimeline
  class Accounts
    EMPTY = [].freeze

    class Actor < SimpleDelegator
      def local? = domain.nil?
      def remote? = !local?
      def instance_actor? = id == -99
      def numeric_ap_id? = id_scheme == 1
      def object_type = :person
      def to_param = username
      def acct = local? ? username : "#{username}@#{domain}"
      def invalidated_username? = username.start_with?('! ')
      def pretty_username = invalidated_username? ? id.to_s : username

      def pretty_acct
        @pretty_acct ||= if invalidated_username?
                           "#{id}@handle.invalid"
                         elsif local?
                           username
                         else
                           "#{username}@#{Addressable::IDNA.to_unicode(domain)}"
                         end
      end
    end

    class Account < Actor
      def sensitized? = !sensitized_at.nil?
      def silenced? = !silenced_at.nil?
      def suspended? = !instance_actor? && !suspended_at.nil?
      def deleted? = !instance_actor? && !requested_deletion_at.nil?
      def unavailable? = deleted? || suspended?
      def locked? = locked
      def discoverable? = !!discoverable
      def group? = actor_type == 'Group'
      def bot? = %w(Application Service).include?(actor_type)
      def moved? = !moved_to_account_id.nil?
      def memorial? = memorial

      def user_shows_application?
        preference('show_application', true)
      end

      def preference(key, default)
        return if user_id.nil?

        @settings ||= user_settings.present? ? JSON.parse(user_settings) : {}
        @settings[key].nil? ? default : @settings[key]
      end

      def fields
        @fields ||= Array(__getobj__.fields).filter_map do |field|
          Field.new(field, local?)
        rescue ArgumentError, TypeError, NoMethodError
          nil
        end
      end

      def emojifiable_text
        @emojifiable_text ||= [note, display_name, fields.map(&:name), fields.map(&:value)].join(' ')
      end
    end

    class Field
      attr_reader :name, :value, :verified_at

      def initialize(attributes, local)
        limit = local ? 255 : 2_047
        @name = attributes['name'].strip[0, limit]
        @value = attributes['value'].strip[0, limit]
        @verified_at = attributes['verified_at']&.to_datetime
      end

      def verified_url
        children = Nokogiri::HTML5.fragment(value).children
        return unless children.size == 1

        link = children.first
        link['href'] if link.name == 'a' && link['href'] == link.text
      rescue ArgumentError
        nil
      end
    end

    # TextFormatter ordinarily resolves bio and field mentions via EntityCache,
    # which can instantiate an Account and query on cache misses.
    class ProfileFormatter < LocalTextFormatter
      def initialize(text, entity_cache, options)
        super(text, options)
        @entity_cache = entity_cache
      end

      private

      attr_reader :entity_cache
    end

    def initialize(db, ids, viewer_id, html: Html.new, content_cache: nil, pipelined: true, follow_scope: nil)
      reset_render_state(viewer_id, html, content_cache)
      @follow_author_ids = follow_scope&.to_set
      return if ids.empty?

      accounts, settings = QueryBatch.run(db, pipelined:) do |batch|
        self.class.enqueue_rows(batch, ids.uniq, viewer_id)
      end
      load_rows(accounts.value, settings.value)

      moved_ids = @accounts.values.filter_map { |account| account.moved_to_account_id unless account.unavailable? }.uniq - @accounts.keys
      if moved_ids.any?
        @accounts.merge!(wrap_accounts(NativeTimelineAccountQueries::ById.call(db, ids: moved_ids, viewer_id:)))
      end
    end

    def self.from_rows(rows, viewer_id, html:, content_cache:)
      new(nil, [], viewer_id, html:, content_cache:).tap { |accounts| accounts.load_rows(rows, nil) }
    end

    def self.from_single_profile(row, viewer_id)
      new(nil, EMPTY, viewer_id).tap do |accounts|
        accounts.load_rows({ row.id => row }, nil)
        accounts.use_profile_settings(row.profile_settings || {})
      end
    end

    def use_profile_settings(settings)
      @profile_settings = settings
    end

    def self.enqueue_rows(batch, ids, viewer_id)
      keys = ['noindex']
      keys << 'email_subscriptions' if Rails.application.config.x.email_subscriptions
      [batch.call(NativeTimelineAccountQueries::ById, ids:, viewer_id:),
       batch.call(NativeTimelineAccountQueries::Settings, keys:)]
    end

    def load_rows(rows, settings)
      @accounts = wrap_accounts(rows)
      @settings = settings
    end

    private def reset_render_state(viewer_id, html, content_cache)
      @viewer_id = viewer_id
      @html = html
      @content_cache = content_cache
      @urls = Urls.instance
      @rendered = {}
      @emojis = {}
      @shortcode_lists = {}
      @emoji_lists = {}
      @profile_notes = {}
      @profile_fields = {}
      @accounts = {}
      @mentions = {}
    end

    def [](id) = @accounts[id]

    def restrict_viewer_follows(author_ids)
      return if @quote_follow_scope_set

      @quote_follow_scope_set = true
      had_follow_scope = !@follow_author_ids.nil?

      # Once a quote is serialized, stock replaces the viewer's lazy follow
      # lookup with a map containing only the page's authoring accounts.
      @follow_author_ids = author_ids.to_set
      if had_follow_scope
        # A context's initial scope can both add and remove follows on replacement.
        @rendered.clear
      else
        @rendered.delete_if do |id, _payload|
          follows_outside_author_map?(id) || follows_outside_author_map?(self[id].moved_to_account_id)
        end
      end
    end

    def following?(id)
      (!@follow_author_ids || @follow_author_ids.include?(id)) && !!self[id]&.followed_by_viewer
    end

    def render(id)
      return unless (account = self[id])

      @rendered[id] ||= render_account(account)
    end

    def enqueue_emojis(batch, texts_by_domain)
      pairs = Set.new
      texts_by_domain.each do |domain, texts|
        Array(texts).each { |text| shortcodes(text).each { |code| pairs.add([code, domain]) } }
      end
      @accounts.each_value do |account|
        next if account.unavailable?

        shortcodes(account.emojifiable_text).each { |code| pairs.add([code, account.domain]) }
      end
      return if pairs.empty?

      codes, domains = pairs.to_a.transpose
      batch.call(NativeTimelineAccountQueries::Emojis, shortcodes: codes, domains:)
    end

    def resolve_extras(emoji_result, mention_result)
      emoji_result&.value&.each do |emoji|
        @emojis[[emoji.shortcode, emoji.domain]] = render_emoji(emoji)
      end
      mention_result&.value&.each do |row|
        @mentions[[row.lookup_username, row.lookup_domain]] = Actor.new(row)
      end
    end

    def enqueue_profile_mentions(batch)
      pairs = Set.new
      @accounts.each_value do |account|
        next unless account.local? && !account.unavailable?

        [account.note, *account.fields.map(&:value)].each do |text|
          Extractor.extract_mentions_or_lists_with_indices(text) do |screen_name, _start, _end|
            username, domain = screen_name.split('@')
            domain = nil if TagManager.instance.local_domain?(domain)
            pairs.add([username.downcase, domain&.downcase]) unless domain == 'handle.invalid'
          end
        end
      end
      return if pairs.empty?

      usernames, domains = pairs.to_a.transpose
      batch.call(NativeTimelineAccountQueries::ByHandle, usernames:, domains:)
    end

    def emojis(text, domain)
      codes = shortcodes(text)
      return EMPTY if codes.empty?

      @emoji_lists[[domain, codes]] ||= codes.filter_map { |shortcode| @emojis[[shortcode, domain]] }
    end

    def mention(username, domain)
      @mentions[[username.downcase, domain&.downcase]]
    end

    private

    def follows_outside_author_map?(id)
      !@follow_author_ids.include?(id) && self[id]&.followed_by_viewer
    end

    def wrap_accounts(rows)
      rows.transform_values { |row| Account.new(row) }
    end

    def shortcodes(text)
      return EMPTY if text.nil? || !text.include?(':')

      @shortcode_lists[text] ||= text.scan(CustomEmoji::SCAN_RE).map!(&:first).uniq
    end

    def render_emoji(emoji)
      options = { collection: 'custom_emojis', attachment: :image, id: emoji.id, filename: emoji.image_file_name,
                  local: emoji.domain.nil?, storage_schema_version: emoji.image_storage_schema_version }
      {
        shortcode: emoji.shortcode,
        url: Assets.attachment_url(**options),
        static_url: Assets.attachment_url(**options, style: :static, format: 'png'),
        visible_in_picker: emoji.visible_in_picker,
      }
    end

    def render_account(account, include_moved: true)
      unavailable = account.unavailable?
      uri = @urls.account_uri(account)
      avatar, avatar_static = profile_image_urls(account, :avatar)
      header, header_static = profile_image_urls(account, :header)

      payload = {
        id: account.id.to_s,
        username: account.pretty_username,
        acct: account.pretty_acct,
        display_name: unavailable ? '' : account.display_name,
        locked: unavailable ? false : account.locked,
        bot: unavailable ? false : account.bot?,
        discoverable: unavailable ? false : account.discoverable,
        indexable: unavailable ? false : account.indexable,
        group: account.group?,
        created_at: account.created_at.in_time_zone.midnight.as_json,
        note: unavailable ? '' : (@profile_notes[account.id] ||= render_note(account)),
        url: @urls.account_url(account) || uri,
        uri: uri,
        avatar: avatar,
        avatar_static: avatar_static,
        avatar_description: unavailable ? '' : account.avatar_description,
        header: header,
        header_static: header_static,
        header_description: unavailable ? '' : account.header_description,
        followers_count: account.followers_count,
        following_count: account.following_count,
        statuses_count: account.statuses_count,
        last_status_at: account.last_status_at&.in_time_zone&.to_date&.iso8601,
        hide_collections: account.hide_collections,
        show_media: account.show_media,
        show_media_replies: account.show_media_replies,
        show_featured: account.show_featured,
      }
      payload[:suspended] = true if unavailable
      payload[:limited] = true if account.silenced?
      payload[:noindex] = account.preference('noindex', global_setting('noindex', false)) if account.local?
      payload[:memorial] = true if account.memorial?
      payload[:feature_approval] = feature_approval(account)
      if Rails.application.config.x.email_subscriptions && global_setting('email_subscriptions', nil)
        payload[:email_subscriptions] = email_subscriptions(account)
      end
      payload[:invalid_handle] = true if account.invalidated_username?

      if include_moved && account.moved?
        moved = self[account.moved_to_account_id] unless unavailable
        payload[:moved] = moved && render_account(moved, include_moved: false)
      end
      payload[:emojis] = unavailable ? [] : emojis(account.emojifiable_text, account.domain)
      payload[:roles] = render_roles(account) if account.local?
      payload[:fields] = unavailable ? EMPTY : (@profile_fields[account.id] ||= render_fields(account))
      payload
    end

    def profile_image_urls(account, attachment)
      filename = account.public_send(:"#{attachment}_file_name") unless account.unavailable?
      options = { collection: 'accounts', attachment: attachment, id: account.id, filename: filename,
                  local: account.local?, storage_schema_version: account.public_send(:"#{attachment}_storage_schema_version") }
      original = Assets.attachment_url(**options)
      static = if !account.unavailable? && account.public_send(:"#{attachment}_content_type") == 'image/gif'
                 Assets.attachment_url(**options, style: :static, format: 'png')
               else
                 original
               end
      [original, static]
    end

    def render_note(account)
      profile_fragment(account, account.note, :note) { format_profile_text(account.note, account.local?) }
    end

    def render_fields(account)
      account.fields.map do |field|
        value = if field.verified_at && !account.local?
                  profile_fragment(account, field.value, :verified_field) { TextFormatter.shortened_link(field.verified_url) }
                else
                  profile_fragment(account, field.value, :field, with_rel_me: true, with_domains: true, multiline: false) do
                    format_profile_text(field.value, account.local?, with_rel_me: true, with_domains: true, multiline: false)
                  end
                end
        { name: field.name, value: value, verified_at: field.verified_at }
      end
    end

    def profile_fragment(account, text, kind, **options, &)
      return yield unless @content_cache

      @content_cache.fetch_profile(id: account.id, updated_at: account.updated_at, text: text, local: account.local?, kind: kind, **options, &)
    end

    def format_profile_text(text, local, **options)
      if local
        ProfileFormatter.new(text, self, options).to_s
      else
        @html.strict(text)
      end
    rescue ArgumentError
      ''.html_safe # rubocop:disable Rails/OutputSafety
    end

    def render_roles(account)
      return [] if account.unavailable? || !account.role_highlighted

      [{ id: account.role_id.to_s, name: account.role_name, color: account.role_color }]
    end

    def feature_approval(account)
      if account.local?
        discoverable = account.discoverable?
        allowed = @viewer_id && discoverable && (!account.locked? || following?(account.id) || account.id == @viewer_id)
        { automatic: discoverable ? [account.locked? ? :followers : :public] : [], manual: [], current_user: allowed ? :automatic : :denied }
      else
        policy = InteractionPolicy.new(account.feature_approval_policy)
        { automatic: policy.automatic.as_keys, manual: policy.manual.as_keys, current_user: remote_feature_policy(account, policy) }
      end
    end

    def remote_feature_policy(account, policy)
      return :denied if @viewer_id.nil?
      return :automatic if account.id == @viewer_id
      return :missing if account.feature_approval_policy.zero?

      %i(automatic manual).each do |kind|
        rule = policy.public_send(kind)
        return kind if rule.public? || (rule.followers? && following?(account.id)) || (rule.following? && account.follows_viewer)
      end
      return :unknown if policy.automatic.unsupported_policy? || policy.manual.unsupported_policy?

      :denied
    end

    def global_setting(key, default)
      @global_settings ||= {}
      @global_settings.fetch(key) do
        if @profile_settings
          @global_settings[key] = @profile_settings.key?(key) ? YAML.safe_load(@profile_settings[key].to_s) : default
        else
          row = @settings[key]
          @global_settings[key] = row ? YAML.safe_load(row.value.to_s) : default
        end
      end
    end

    def email_subscriptions(account)
      return if account.user_id.nil?

      permissions = account.role_permissions.to_i
      administrator = account.role_id != -99 && permissions.anybits?(1 << 0)
      allowed = administrator || (permissions | account.everyone_permissions).anybits?(1 << 22)
      allowed && account.preference('email_subscriptions', false)
    end
  end
end
