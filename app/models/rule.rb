# frozen_string_literal: true

# == Schema Information
#
# Table name: rules
#
#  id         :bigint(8)        not null, primary key
#  deleted_at :datetime
#  hint       :text             default(""), not null
#  priority   :integer          default(0), not null
#  text       :text             default(""), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
# Plain ActiveModel replacement for the retired Rule ActiveRecord model.
class Rule
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  extend ActiveModel::Naming

  TEXT_SIZE_LIMIT = 300

  INSERT_LABEL = 'RuleQueries::Insert'.freeze
  UPDATE_LABEL = 'RuleQueries::Update'.freeze
  DELETE_LABEL = 'RuleQueries::Delete'.freeze

  attribute :id, :integer, limit: 8
  attribute :deleted_at, ActiveModel::Type::DateTime.new
  attribute :hint, :string, default: ''
  attribute :priority, :integer, default: 0
  attribute :text, :string, default: ''
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :text, presence: true, length: { maximum: TEXT_SIZE_LIMIT }

  class Collection
    include Enumerable

    def initialize(mode: :kept, ids: nil)
      @mode = mode
      @ids = ids
    end

    def kept
      Collection.new(mode: :kept, ids: @ids)
    end

    def with_discarded
      Collection.new(mode: :all, ids: @ids)
    end

    def ordered
      self
    end

    def includes(*) = self

    def where(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      raise ArgumentError, "unsupported Rule conditions #{attrs.inspect}" unless attrs.keys == [:id]

      Collection.new(mode: @mode, ids: Array(attrs[:id]).map(&:to_i))
    end

    def exists?
      if @ids.nil? && @mode == :kept
        !Rule.read { |db| RuleQueries::KeptExists.call(db) }.nil?
      else
        !to_a.empty?
      end
    end

    def pluck(*columns)
      to_a.map { |record| columns.size == 1 ? record.public_send(columns.first) : columns.map { |c| record.public_send(c) } }
    end

    def to_a
      rows = Rule.read do |db|
        if @ids
          RuleQueries::WithDiscardedByIds.call(db, ids: @ids)
        elsif @mode == :kept
          RuleQueries::Kept.call(db)
        else
          RuleQueries::All.call(db)
        end
      end
      records = rows.map { |row| Rule.from_row(row) }
      records.select!(&:kept?) if @ids && @mode == :kept
      records
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary
    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def first = to_a.first
    def last = to_a.last
    def include?(record) = to_a.include?(record)
  end

  class Translations
    include Enumerable

    def initialize(rule)
      @rule = rule
      @records = nil
      @preloaded = false
    end

    def preload(records)
      @records = records || []
      @preloaded = true
      self
    end

    def load_records
      return @records if @preloaded || @records

      @records = if @rule.id
                   RuleTranslation.read { |db| RuleTranslationQueries::ByRuleId.call(db, rule_id: @rule.id) }
                                .map { |row| RuleTranslation.from_row(row) }
                 else
                   []
                 end
    end

    def to_a
      load_records.dup
    end
    alias to_ary to_a

    def build(attributes = {})
      record = RuleTranslation.new(attributes.merge(rule_id: @rule.id))
      load_records
      @records << record
      record
    end

    def create!(attributes = {})
      raise ArgumentError, 'save the rule before adding a translation' unless @rule.persisted?

      records = load_records
      translation = RuleTranslation.new(attributes.merge(rule: @rule))
      translation.save!
      records << translation
      translation
    end

    def pluck(*columns)
      to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    def include?(record) = to_a.include?(record)

    def for_locale(locale)
      language = I18n::Locale::Tag.tag(locale).to_a.first
      Collection.new(@rule, to_a.select { |t| t.language == language })
    end

    def by_language_length = self

    class Collection
      include Enumerable

      def initialize(rule, records)
        @rule = rule
        @records = records
      end

      def by_language_length
        @records = @records.sort_by { |t| -t.language.to_s.length }
        self
      end

      def first = @records.first
      def to_a = @records
      def each(&block) = @records.each(&block)
      def empty? = @records.empty?
      def size = @records.size
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      instantiate(row.to_h)
    end

    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end

    def all
      Collection.new(mode: :all)
    end
    alias unscoped all

    def with_discarded
      Collection.new(mode: :all)
    end

    def kept
      Collection.new(mode: :kept)
    end

    def ordered
      Collection.new(mode: :kept)
    end

    def where(conditions = {})
      Collection.new(mode: :all).where(conditions)
    end

    def find(id)
      row = read { |db| RuleQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Rule with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:id)
        row = read { |db| RuleQueries::Find.call(db, id: attrs[:id]) }
        row ? from_row(row) : nil
      else
        ordered.to_a.find { |r| attrs.all? { |k, v| r.public_send(k) == v } }
      end
    end

    def count
      read { |db| RuleQueries::Count.call(db) }
    end

    def create(attributes = {})
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = new(attributes)
      record.save!
      record
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    @translations = nil
    @translations_save = nil
    @translations_destroy = nil
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def kept? = deleted_at.nil?
  def discarded? = !kept?

  def translations
    @translations ||= Translations.new(self)
  end

  def preload_translations(records)
    translations.preload(records)
    self
  end

  def translations_attributes=(value)
    hash = if value.respond_to?(:to_unsafe_h)
             value.to_unsafe_h
           elsif value.respond_to?(:to_h)
             value.to_h
           else
             value
           end
    entries = hash.is_a?(Hash) ? hash.values : Array(hash)
    @translations_save ||= []
    @translations_destroy ||= []
    entries.each do |entry|
      attrs = entry.respond_to?(:to_h) ? entry.to_h.stringify_keys : entry.stringify_keys
      destroy = %w(1 true).include?(attrs['_destroy'].to_s)
      id = attrs['id'].presence&.to_i
      if id
        record = translations.to_a.find { |t| t.id == id }
        next unless record

        if destroy
          @translations_destroy << record unless @translations_destroy.include?(record)
        else
          record.assign_attributes(attrs.slice('language', 'text', 'hint'))
          @translations_save << record unless @translations_save.include?(record)
        end
      elsif !destroy
        record = translations.build(attrs.slice('language', 'text', 'hint'))
        @translations_save << record
      end
    end
  end

  def translation_for(locale)
    language = I18n::Locale::Tag.tag(locale).to_a.first
    if id
      rows = self.class.read { |db| RuleTranslationQueries::ByRuleIdForLocale.call(db, rule_id: id, language:) }
      return RuleTranslation.from_row(rows.first) if rows.any?
    end

    RuleTranslation.new(language: language.to_s, text: text, hint: hint)
  end

  def move!(offset)
    rules = self.class.ordered.to_a
    position = rules.index(self)
    raise ArgumentError, 'rule is not in the kept list' if position.nil?

    rules.delete_at(position)
    rules.insert(position + offset, self)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |_db, _tx|
      rules.each_with_index do |rule, index|
        rule.update!(priority: index) unless rule.priority == index
      end
    end
  end

  def save
    return false unless valid_nested?

    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid? && valid_nested?

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        RuleQueries::Insert.call(
          db, deleted_at:, hint: hint.to_s, priority: priority || 0, text: text.to_s,
              created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        RuleQueries::Update.call(
          db, id:, deleted_at:, hint: hint.to_s, priority: priority || 0, text: text.to_s, updated_at: now
        )
      end
    end
    self.updated_at = row.updated_at
    @new_record = false
    persist_nested_translations!
    @translations = nil
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(ActiveModel::ValidationError, self)
  end

  def discard
    return false if discarded?

    self.deleted_at = Time.now.utc
    update!
    true
  end

  def discard!
    discard || raise(Mastodon::Persistence::RecordNotDestroyed, 'Rule was not discarded')
  end

  def destroy
    return if new_record?

    self.class.write(DELETE_LABEL) { |db| RuleQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def to_param
    id&.to_s
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def validate_nested_translations?
    @translations_save ||= []
    @translations_save.all? do |record|
      record.rule_id = id if id
      record.valid?
    end
  end

  def validate_nested_translations
    return if validate_nested_translations?

    errors.add(:base, 'translations are invalid')
  end

  def valid_nested?
    return true if @translations_save.nil? || @translations_save.empty?

    valid = validate_nested_translations?
    errors.add(:base, 'translations are invalid') unless valid
    valid
  end

  def persist_nested_translations!
    (@translations_destroy || []).each do |record|
      record.destroy unless record.new_record?
    end
    (@translations_save || []).each do |record|
      record.rule_id = id
      next if record.destroyed?

      record.new_record? ? record.save! : record.save!
    end
    @translations_destroy = []
    @translations_save = []
  end
end
