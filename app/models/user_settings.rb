# frozen_string_literal: true

class UserSettings
  class Error < StandardError; end
  class KeyError < Error; end

  @definitions = {}

  class << self
    def keys = @definitions.keys
    def definition_for(key) = @definitions[key.to_sym]
    def definition_for?(key) = @definitions.key?(key.to_sym)

    private

    def setting(key, **options)
      @definitions[key] = Setting.new(key, options)
    end

    def namespace(key, &block)
      @definitions.merge!(Namespace.new(key).configure(&block).definitions)
    end
  end

  setting :always_send_emails, default: false
  setting :aggregate_reblogs, default: true
  setting :theme, default: -> { ::Setting.theme }
  setting :noindex, default: -> { ::Setting.noindex }
  setting :show_application, default: true
  setting :default_language, default: nil
  setting :default_sensitive, default: false
  setting :default_privacy, default: nil, in: %w(public unlisted private)
  setting :default_quote_policy, default: 'public', in: %w(public followers nobody)
  setting :email_subscriptions, default: false
  setting :display_own_boosts, default: false
  setting :display_own_posts, default: true

  @definitions[:indexable] = @definitions.fetch(:noindex).inverse_of(:indexable)

  namespace :web do
    setting :advanced_layout, default: false
    setting :trends, default: true
    setting :use_blurhash, default: true
    setting :use_pending_items, default: false
    setting :use_system_font, default: false
    setting :use_system_scrollbars, default: false
    setting :disable_swiping, default: false
    setting :disable_hover_cards, default: false
    setting :delete_modal, default: true
    setting :reblog_modal, default: false
    setting :quick_boosting, default: false
    setting :missing_alt_text_modal, default: true
    setting :reduce_motion, default: false
    setting :expand_content_warnings, default: false
    setting :display_media, default: 'default', in: %w(hide_all default show_all)
    setting :auto_play, default: false
    setting :emoji_style, default: 'auto', in: %w(auto native twemoji)
    setting :color_scheme, default: 'auto', in: %w(auto light dark)
    setting :contrast, default: 'auto', in: %w(auto high)
    setting :theme_color, default: 'indigo' # TODO: dynamic inclusion checking?
    setting :show_stats_in_feed, default: true
  end

  namespace :notification_emails do
    setting :follow, default: true
    setting :reblog, default: false
    setting :favourite, default: false
    setting :mention, default: true
    setting :quote, default: true
    setting :follow_request, default: true
    setting :report, default: true
    setting :pending_account, default: true
    setting :trends, default: true
    setting :appeal, default: true
    setting :software_updates, default: 'critical', in: %w(none critical patch all)
    setting :end_of_support, default: true
    setting :moderation_suggestions, default: true
  end

  namespace :interactions do
    setting :must_be_follower, default: false
    setting :must_be_following, default: false
    setting :must_be_following_dm, default: false
  end

  @definitions.freeze

  # Form model interface.
  def to_model = self
  def to_key = ''
  def persisted? = false
  def type_for_attribute(key) = self.class.definition_for(key)&.type
  def has_attribute?(key) = self.class.definition_for?(key) # rubocop:disable Naming/PredicatePrefix

  attr_reader :edits

  def initialize(original_hash)
    @values = (original_hash || {}).dup
    @edits = {}
  end

  def [](key, &default)
    definition = self.class.definition_for(key)

    raise KeyError, "Undefined setting: #{key}" if definition.nil?

    definition.value_for(key, @values[definition.key], &default)
  end

  def []=(key, value)
    definition = self.class.definition_for(key)

    raise KeyError, "Undefined setting: #{key}" if definition.nil?

    typecast_value = definition.type_cast(value)

    raise ArgumentError, "Invalid value for setting #{definition.key}: #{typecast_value}" if definition.in.present? && definition.in.exclude?(typecast_value)

    stored = definition.value_for(key, typecast_value) unless typecast_value.nil?
    apply_edit(definition.key, stored)
  end

  # Only touched keys win over concurrent changes. A full replacement also
  # drops keys absent from the draft. Neither operation mutates the baseline.
  def applied_to(previous, replace:)
    return self.class.new(@values) if replace

    self.class.new(previous.as_json).merge_edits!(@edits)
  end

  def merge_edits!(edits)
    edits.each { |key, value| apply_edit(key, value) }
    self
  end

  def update(params)
    params.each do |k, v|
      self[k] = v unless v.nil?
    end
  end

  keys.each do |key|
    define_method(key) do
      self[key]
    end
  end

  def as_json = @values

  private

  # Keys and values are already canonical here, including inverse aliases.
  def apply_edit(key, value)
    value.nil? ? @values.delete(key) : @values[key] = value
    @edits[key] = value
  end
end
