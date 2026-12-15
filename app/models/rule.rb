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

    def to_a = Rule.ordered_records
    alias to_ary to_a

    def each(&block) = to_a.each(&block)
    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary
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

    def ordered
      Collection.new
    end

    def ordered_records
      read { |db| RuleQueries::Kept.call(db) }.map { |row| from_row(row) }
    end

    def ordered_with_translations
      read { |db| load_with_translations(db, RuleQueries::Kept.call(db)) }
    end

    def referenced_rules(ids, translations: false)
      read do |db|
        rows = RuleQueries::WithDiscardedByIds.call(db, ids:)
        translations ? load_with_translations(db, rows) : rows.map { |row| from_row(row) }
      end
    end

    def referenced_count(ids)
      return 0 if ids.empty?

      read { |db| RuleQueries::CountReferenced.call(db, ids:) }
    end

    def kept_rules?
      !read { |db| RuleQueries::KeptExists.call(db) }.nil?
    end

    def destroy_all
      read { |db| RuleQueries::All.call(db) }.each { |row| from_row(row).destroy }
    end

    def load_with_translations(db, rows)
      translations = RuleTranslationQueries::ForRules.call(db, ids: rows.map(&:id))
      rows.map do |row|
        records = Array(translations[row.id]).map { |translation| RuleTranslation.from_row(translation) }
        from_row(row).preload_translations(records)
      end
    end
    private :load_with_translations

    def find(id)
      row = read { |db| RuleQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Rule with 'id'=#{id.inspect}")
    end

    def find_by(id:)
      row = read { |db| RuleQueries::Find.call(db, id:) }
      row && from_row(row)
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
    @translations_by_language = nil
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
    @translations_by_language = Array(records).index_by(&:language)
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
      next if attrs['text'].blank? && !destroy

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
    if @translations_by_language
      translation = @translations_by_language[language]
      return translation if translation
    elsif id
      rows = self.class.read { |db| RuleTranslationQueries::ByRuleIdForLocale.call(db, rule_id: id, language:) }
      return RuleTranslation.from_row(rows.first) if rows.any?
    end

    RuleTranslation.new(language: language.to_s, text: text, hint: hint)
  end

  def move!(offset)
    rules = self.class.ordered_records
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
    @translations_by_language = nil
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
