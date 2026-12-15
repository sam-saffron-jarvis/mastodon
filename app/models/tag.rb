# frozen_string_literal: true

# == Schema Information
#
# Table name: tags
#
#  id                  :bigint(8)        not null, primary key
#  display_name        :string
#  last_status_at      :datetime
#  listable            :boolean
#  max_score           :float
#  max_score_at        :datetime
#  name                :string           default(""), not null
#  requested_review_at :datetime
#  reviewed_at         :datetime
#  trendable           :boolean
#  usable              :boolean
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#
class Tag
  include StatusGraph::Record

  HASHTAG_SEPARATORS = "_\u00B7\u30FB\u200c"
  HASHTAG_FIRST_SEQUENCE_CHUNK_ONE = "[[:word:]_][[:word:]#{HASHTAG_SEPARATORS}]*[[:alpha:]#{HASHTAG_SEPARATORS}]".freeze
  HASHTAG_FIRST_SEQUENCE_CHUNK_TWO = "[[:word:]#{HASHTAG_SEPARATORS}]*[[:word:]_]".freeze
  HASHTAG_FIRST_SEQUENCE = "(#{HASHTAG_FIRST_SEQUENCE_CHUNK_ONE}#{HASHTAG_FIRST_SEQUENCE_CHUNK_TWO})".freeze
  HASHTAG_LAST_SEQUENCE = '([[:word:]_]*[[:alpha:]][[:word:]_]*)'
  HASHTAG_NAME_PAT = "#{HASHTAG_FIRST_SEQUENCE}|#{HASHTAG_LAST_SEQUENCE}".freeze

  HASHTAG_RE = /(?<=^|[[:space:]])[#＃](#{HASHTAG_NAME_PAT})/
  HASHTAG_NAME_RE = /\A(#{HASHTAG_NAME_PAT})\z/i
  HASHTAG_INVALID_CHARS_RE = /[^[:alnum:]\u0E47-\u0E4E#{HASHTAG_SEPARATORS}]/

  RECENT_STATUS_LIMIT = 1000
  RECENT_STATUS_MAX_AGE = 1.year

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new
  F = ActiveModel::Type::Float.new

  attribute :id, I
  attribute :display_name, ActiveModel::Type::String.new
  attribute :last_status_at, T
  attribute :listable, B
  attribute :max_score, F
  attribute :max_score_at, T
  attribute :name, ActiveModel::Type::String.new, default: ''
  attribute :requested_review_at, T
  attribute :reviewed_at, T
  attribute :trendable, B
  attribute :usable, B
  attribute :created_at, T
  attribute :updated_at, T

  alias_method :display_name_value, :display_name
  alias_method :display_name_value=, :display_name=
  alias_method :name_value, :name
  alias_method :name_value=, :name=
  alias_method :listable_value, :listable
  alias_method :listable_value=, :listable=
  alias_method :trendable_value, :trendable
  alias_method :trendable_value=, :trendable=
  alias_method :usable_value, :usable
  alias_method :usable_value=, :usable=

  def name
    name_value
  end

  def name=(value)
    self.name_value = self.class.normalize_value_for(:name, value)
  end

  def display_name
    display_name_value || name
  end

  def display_name=(value)
    self.display_name_value = self.class.normalize_value_for(:display_name, value)
  end

  validates :name, presence: true, format: { with: HASHTAG_NAME_RE }
  validates :display_name, format: { with: HASHTAG_NAME_RE }
  validate :validate_display_name
  validate :validate_name_change
  validate :validate_display_name_change
  def formatted_name
    "##{display_name}"
  end

  def usable
    usable_value.nil? ? true : usable_value
  end

  def usable?
    usable
  end

  def usable=(value)
    self.usable_value = value
  end

  def listable
    listable_value.nil? ? true : listable_value
  end

  def listable?
    listable
  end

  def listable=(value)
    self.listable_value = value
  end

  def trendable
    trendable_value.nil? ? Setting.trendable_by_default : trendable_value
  end

  def trendable?
    trendable
  end

  def trendable=(value)
    self.trendable_value = value
  end

  def reviewed?
    reviewed_at.present?
  end

  def requires_review?
    reviewed_at.nil?
  end

  def requested_review?
    requested_review_at.present?
  end

  def requires_review_notification?
    requires_review? && !requested_review?
  end

  def to_param
    name
  end

  def to_log_human_identifier
    formatted_name
  end

  def decaying?
    max_score_at && max_score_at >= Trends.tags.options[:max_score_cooldown].ago && max_score_at < 1.day.ago
  end

  def record_status_usage!(status_time)
    now = Time.now.utc.floor(6)
    stale_before = now - 12.hours
    return false if last_status_at && (last_status_at >= status_time || last_status_at >= stale_before)

    row = self.class.write do |db, transaction|
      result = TagQueries::RecordStatusUsage.call(db, id: id, status_time: status_time.getutc.floor(6),
                                                       updated_at: now, stale_before: stale_before)
      transaction.after_commit { TagIndexSync.enqueue([id]) } if result && Chewy.enabled?
      result
    end
    return false unless row

    self.last_status_at = row.last_status_at
    self.updated_at = row.updated_at
    @saved_snapshot.merge!('last_status_at' => last_status_at, 'updated_at' => updated_at) if @saved_snapshot
    true
  end

  def record_trend_peak!(score:, at_time:)
    self.class.write do |db|
      RankedTrendQueries::UpdateTagPeak.call(db, id: id, score: score, at_time: at_time.to_time.getutc.floor(6))
    end
    self.max_score = score
    self.max_score_at = at_time
  end

  def request_review!
    row = self.class.write do |db|
      RankedTrendQueries::RequestTagReview.call(db, id: id, at_time: Time.now.utc.floor(6), trendable_by_default: Setting.trendable_by_default)
    end
    return false unless row

    self.requested_review_at = row.requested_review_at
    self.updated_at = row.updated_at
    true
  end

  def history
    @history ||= Trends::History.new('tags', id)
  end

  def validate_name_change
    return unless persisted? && @saved_snapshot

    previous = @saved_snapshot['name']
    errors.add(:name, I18n.t('tags.does_not_match_previous_name')) if previous.present? && !previous.casecmp(name.to_s).zero?
  end

  def validate_display_name_change
    return unless persisted? && @saved_snapshot

    previous = @saved_snapshot['display_name']
    return if previous == display_name_value

    errors.add(:display_name, I18n.t('tags.does_not_match_previous_name')) unless self.class.normalize_value_for(:name, display_name.to_s).casecmp(name.to_s).zero?
  end

  def trend
    return @trend if defined?(@trend)

    @trend = id && TagTrend.find_by(tag_id: id)
  end

  def preload_trend(record)
    @trend = record
    self
  end

  def statuses
    @statuses ||= begin
      ids = self.class.read { |db| StatusGraphQueries::StatusIdsForTag.call(db, tag_id: id, limit: RECENT_STATUS_LIMIT) }
      Status.find_many(ids)
    end
  end

  class Selection
    include Enumerable

    def initialize(query, count_query, key, values)
      @query = query
      @count_query = count_query
      @binds = { key => values }
      @empty = values.empty?
    end

    def to_a
      @records ||= if @empty
                     []
                   else
                     Tag.read { |db| @query.call(db, **@binds) }.map { |row| Tag.instantiate(row.to_h) }
                   end
    end
    alias to_ary to_a

    def each(&block)
      return enum_for(:each) unless block

      to_a.each(&block)
    end

    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def size = to_a.size
    alias length size

    def count(*args, &block)
      return to_a.count(*args, &block) if args.any? || block
      return 0 if @empty

      Tag.read { |db| @count_query.call(db, **@binds) }
    end

    def exists? = count.positive?
    def empty? = !exists?

    def ==(other)
      other.respond_to?(:to_ary) && to_a == other.to_ary
    end
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountTags.call(db) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindTag.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Tag with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:id]
        cast = cast_id(attrs[:id])
        return unless cast

        row = read { |db| StatusGraphQueries::FindTag.call(db, id: cast) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      if attrs.keys == [:name] && attrs[:name]
        row = read { |db| StatusGraphQueries::TagByName.call(db, name: normalize_value_for(:name, attrs[:name])) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      raise ArgumentError, "Unsupported Tag condition: #{attributes.inspect}"
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:id]
        ids = Array(attrs[:id]).map { |id| cast_id(id) }.compact.uniq
        return Selection.new(StatusGraphQueries::TagsByIds, TagQueries::CountByIds, :ids, ids)
      end
      if attrs.keys == [:name]
        names = Array(attrs[:name]).map { |n| normalize_value_for(:name, n) }.compact
        return Selection.new(StatusGraphQueries::TagMatchingName, TagQueries::CountByNames, :names, names)
      end
      raise ArgumentError, "Unsupported Tag condition: #{attributes.inspect}"
    end

    def preferred_duplicates(ids)
      ids = ids.filter_map { |id| cast_id(id) }.uniq
      return [] if ids.empty?

      read { |db| TagQueries::PreferredDuplicates.call(db, ids: ids) }.map { |row| instantiate(row.to_h) }
    end

    def create(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end

    def find_or_create_by(attributes = nil, **kwargs, &block)
      attrs = (attributes || {}).to_h.merge(kwargs).symbolize_keys
      key = attrs[:id] ? attrs.slice(:id) : attrs.slice(:name).compact
      existing = find_by(key) if key.present?
      existing || create(attrs, &block)
    rescue Mastodon::Persistence::RecordNotUnique
      (find_by(key) if key.present?) || raise
    end

    def find_or_create_by!(attributes = nil, **kwargs, &block)
      attrs = (attributes || {}).to_h.merge(kwargs).symbolize_keys
      key = attrs[:id] ? attrs.slice(:id) : attrs.slice(:name).compact
      existing = find_by(key) if key.present?
      existing || create!(attrs, &block)
    rescue Mastodon::Persistence::RecordNotUnique
      (find_by(key) if key.present?) || raise
    end

    def find_or_create_by_names(name_or_names)
      names = Array(name_or_names).map { |str| [normalize_value_for(:name, str), str] }.uniq(&:first)

      names.map do |name, display_name|
        tag = begin
          matching_name(name).first || create!(name:, display_name:)
        rescue Mastodon::Persistence::RecordNotUnique
          find_normalized(name)
        end

        yield tag if block_given?
        tag
      end
    end

    def matching_name(name_or_names)
      names = Array(name_or_names).map { |name| normalize_value_for(:name, name) }.compact
      return [] if names.empty?

      read { |db| StatusGraphQueries::TagMatchingName.call(db, names: names) }
        .map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def find_normalized(name)
      matching_name(name).first
    end

    def find_normalized!(name)
      find_normalized(name) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Tag")
    end

    def find_usable_normalized!(input)
      name = normalize_value_for(:name, input)
      row = read { |db| StatusGraphQueries::UsableTagByName.call(db, name: name) }
      return instantiate(row.to_h) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Tag"
    end

    def suggestions_for_account(account, limit:)
      rows = read do |db|
        StatusGraphQueries::TagSuggestionsForAccount.call(db, account_id: account.id,
                                                         min_id: Mastodon::Snowflake.id_at(RECENT_STATUS_MAX_AGE.ago),
                                                         scan_limit: RECENT_STATUS_LIMIT, limit: limit)
      end
      rows.map { |row| instantiate(row.to_h) }
    end

    def search_for(term, limit = 5, offset = 0, options = {})
      term = normalize_value_for(:name, term.to_s)
      parts = []
      binds = { pattern: search_prefix_for(term), limit: limit, offset: offset }
      parts << :listable if options.fetch(:exclude_unlistable, true)
      if options[:exclude_unreviewed]
        parts << :reviewed_or_exact
        binds[:term] = term
      end
      query = parts.empty? ? TagQueries::Search : TagQueries::Search.variant(*parts)
      read { |db| query.call(db, **binds) }.map { |row| instantiate(row.to_h) }
    end

    def search_prefix_for(term)
      "#{term.gsub(/[\\%_]/) { |character| "\\#{character}" }}%"
    end

    def listable
      read { |db| StatusGraphQueries::TagsListable.call(db) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def reviewed
      read { |db| StatusGraphQueries::TagReviewed.call(db) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def unreviewed
      read { |db| StatusGraphQueries::TagUnreviewed.call(db) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def matches_name(term)
      pattern = search_prefix_for(normalize_value_for(:name, term.to_s))
      read { |db| StatusGraphQueries::TagMatchesName.call(db, pattern: pattern) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def not_featured_by(account)
      account_id = account.respond_to?(:id) ? account.id : account
      read { |db| StatusGraphQueries::TagNotFeaturedBy.call(db, account_id: account_id) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def recently_used(account)
      account_id = account.respond_to?(:id) ? account.id : account
      rows = read do |db|
        StatusGraphQueries::TagRecentlyUsed.call(db, account_id: account_id, min_id: Mastodon::Snowflake.id_at(RECENT_STATUS_MAX_AGE.ago).to_i, limit: RECENT_STATUS_LIMIT)
      end
      rows.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def normalize_value_for(attribute, value)
      return if value.nil?

      case attribute.to_sym
      when :name
        HashtagNormalizer.new.normalize(value.to_s)
      when :display_name
        value.to_s.gsub(HASHTAG_INVALID_CHARS_RE, '')
      else
        value
      end
    end
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    return false if validate && !valid?

    binds = {
      display_name: display_name_value, last_status_at: last_status_at&.getutc&.floor(6),
      listable: listable_value, max_score: max_score, max_score_at: max_score_at&.getutc&.floor(6),
      name: name_value, requested_review_at: requested_review_at&.getutc&.floor(6),
      reviewed_at: reviewed_at&.getutc&.floor(6), trendable: trendable_value, usable: usable_value,
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
    row = self.class.write do |db, transaction|
      saved = if new_record?
                StatusGraphQueries::InsertTag.call(db, **binds)
              else
                StatusGraphQueries::UpdateTag.call(db, id: id, **binds.except(:created_at))
              end
      transaction.after_commit { TagIndexSync.enqueue([saved.id]) } if saved && Chewy.enabled? && validate
      saved
    end
    return false unless row

    assign_attributes(row.to_h)
    @saved_changes = changes
    mark_persisted
    true
  rescue PG::Error => e
    translated = StatusGraph::Record::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise translated, "#{e.class}: #{e.message}" if translated

    raise
  end

  def saved_changes = @saved_changes || {}
  def saved_changes? = saved_changes.present?

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def update_columns(attributes)
    assign_attributes(attributes)
    save(validate: false)
  end

  def touch(attribute = nil)
    now = Time.now.utc
    public_send(:"#{attribute}=", now) if attribute
    self.updated_at = now
    save(validate: false)
  end

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def destroy
    TagFollows.destroy_dependents(tag_id: id) if defined?(TagFollows)
    if persisted?
      self.class.write do |db, transaction|
        StatusGraphQueries::DeleteTag.call(db, id: id)
        transaction.after_commit { TagIndexSync.enqueue([id]) } if Chewy.enabled?
      end
    end
    mark_destroyed
    self
  end

  private

  def validate_display_name
    return if display_name.blank?

    errors.add(:display_name, :invalid) unless HASHTAG_NAME_RE.match?(display_name)
  end

  private

  def reset_association_caches_for_reload
    %i(@trend @statuses @saved_changes).each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end

end
