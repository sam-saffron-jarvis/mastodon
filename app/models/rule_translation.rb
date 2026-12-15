# frozen_string_literal: true

# == Schema Information
#
# Table name: rule_translations
#
#  id         :bigint(8)        not null, primary key
#  hint       :text             default(""), not null
#  language   :string           not null
#  text       :text             default(""), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  rule_id    :bigint(8)        not null
#
# Plain ActiveModel replacement for the retired RuleTranslation AR model.
class RuleTranslation
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  INSERT_LABEL = 'RuleTranslationQueries::Insert'.freeze
  UPDATE_LABEL = 'RuleTranslationQueries::Update'.freeze
  DELETE_LABEL = 'RuleTranslationQueries::Delete'.freeze
  DELETE_BY_RULE_LABEL = 'RuleTranslationQueries::DeleteByRuleId'.freeze

  attribute :id, :integer, limit: 8
  attribute :rule_id, :integer, limit: 8
  attribute :language, :string
  attribute :text, :string, default: ''
  attribute :hint, :string, default: ''
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :language, presence: true
  validates :text, presence: true, length: { maximum: Rule::TEXT_SIZE_LIMIT }
  validate :validate_unique_language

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

    def languages
      read { |db| RuleTranslationQueries::Languages.call(db) }
    end

    def find(id)
      row = read { |db| RuleTranslationQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find RuleTranslation with 'id'=#{id.inspect}")
    end

    def count
      read { |db| RuleTranslationQueries::Count.call(db) }
    end

    def for_locale(locale)
      Collection.new(rule_id: nil, language: I18n::Locale::Tag.tag(locale).to_a.first)
    end

    def all = Collection.new
    def by_language_length = all.by_language_length
  end

  class Collection
    include Enumerable

    def initialize(rule_id: nil, language: nil)
      @rule_id = rule_id
      @language = language
    end

    def for_locale(locale)
      Collection.new(rule_id: @rule_id, language: I18n::Locale::Tag.tag(locale).to_a.first)
    end

    def by_language_length = self

    def to_a
      rows = RuleTranslation.read do |db|
        if @language && @rule_id
          RuleTranslationQueries::ByRuleIdForLocale.call(db, rule_id: @rule_id, language: @language)
        elsif @language
          RuleTranslationQueries::ForLocale.call(db, language: @language)
        elsif @rule_id
          RuleTranslationQueries::ByRuleId.call(db, rule_id: @rule_id)
        else
          RuleTranslationQueries::ByLanguageLength.call(db)
        end
      end
      rows.map { |row| RuleTranslation.from_row(row) }
    end

    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    alias to_ary to_a
    def first = to_a.first
    def empty? = to_a.empty?
    def size = to_a.size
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
    @rule = nil
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def hint?
    hint.present?
  end

  def rule
    return @rule if @rule && @rule.id == rule_id

    @rule = Rule.find_by(id: rule_id) if rule_id
  end

  def rule=(value)
    @rule = value
    self.rule_id = value&.id
  end

  def save
    return false unless valid?

    save!
    true
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    if @rule&.new_record?
      @rule.save!
      self.rule_id = @rule.id
    end

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        RuleTranslationQueries::Insert.call(
          db, hint: hint.to_s, language: language.to_s, text: text.to_s, rule_id:,
              created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        RuleTranslationQueries::Update.call(
          db, id:, hint: hint.to_s, language: language.to_s, text: text.to_s, updated_at: now
        )
      end
    end
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    update(attributes) || raise(ActiveModel::ValidationError, self)
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| RuleTranslationQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'RuleTranslation was not destroyed')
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

  def validate_unique_language
    return if language.blank? || rule_id.nil?

    exists = self.class.read do |db|
      RuleTranslationQueries::ExistsByRuleAndLanguage.call(db, rule_id:, language:, except_id: id.to_i)
    end
    errors.add(:language, :taken) if exists
  end
end
