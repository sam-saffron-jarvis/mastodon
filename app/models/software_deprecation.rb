# frozen_string_literal: true

# == Schema Information
#
# Table name: software_deprecations
#
#  id             :bigint(8)        not null, primary key
#  branch         :string           not null
#  end_of_support :date             not null
#  warning_issued :integer          not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#
# Plain ActiveModel replacement for the retired SoftwareDeprecation AR model.
class SoftwareDeprecation
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  WARNINGS = {
    'none' => 0,
    'three_months_warning' => 1,
    'two_weeks_warning' => 2,
    'out_of_support_warning' => 3,
  }.freeze
  WARNING_NAMES = WARNINGS.invert.freeze

  INSERT_LABEL = 'SoftwareDeprecationQueries::Insert'.freeze
  UPDATE_LABEL = 'SoftwareDeprecationQueries::UpdateAll'.freeze
  DELETE_LABEL = 'SoftwareDeprecationQueries::Delete'.freeze
  DELETE_BY_BRANCH_LABEL = 'SoftwareDeprecationQueries::DeleteByBranchNot'.freeze

  attribute :id, :integer, limit: 8
  attribute :branch, :string
  attribute :end_of_support, ActiveModel::Type::Date.new
  attribute :warning_issued, :integer, default: 0
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  class Collection
    include Enumerable

    def initialize
    end

    def to_a
      SoftwareDeprecation.read { |db| SoftwareDeprecationQueries::All.call(db) }
                         .map { |row| SoftwareDeprecation.from_row(row) }
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    def first = to_a.first
    def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
  end

  class Builder
    def initialize(attributes)
      @attributes = attributes
    end

    def find_or_create_by(branch:)
      existing = SoftwareDeprecation.find_by(branch:)
      return existing if existing

      attrs = { branch:, end_of_support: @attributes[:end_of_support], warning_issued: @attributes[:warning_issued] || :none }
      record = SoftwareDeprecation.new(attrs)
      record.save!
      record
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
      Collection.new
    end
    alias unscoped all

    def pluck(*columns)
      all.pluck(*columns)
    end

    def count
      read { |db| SoftwareDeprecationQueries::Count.call(db) }
    end

    def create_with(attributes = {})
      Builder.new(attributes.symbolize_keys)
    end

    def find_by(branch: nil, **attrs)
      key = branch || attrs[:branch]
      row = read { |db| SoftwareDeprecationQueries::FindByBranch.call(db, branch: key.to_s) }
      row ? from_row(row) : nil
    end

    def find_by!(branch: nil, **attrs)
      find_by(branch:, **attrs) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find SoftwareDeprecation")
    end

    def find(id)
      row = read { |db| SoftwareDeprecationQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find SoftwareDeprecation with 'id'=#{id.inspect}")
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

    def clear_irrelevant_branches!
      write(DELETE_BY_BRANCH_LABEL) do |db|
        SoftwareDeprecationQueries::DeleteByBranchNot.call(db, branch: current_branch)
      end
    end

    def current
      find_by(branch: current_branch)
    end

    def current_branch
      Mastodon::Version.gem_version.segments[...2].join('.')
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
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def warning_issued
    WARNING_NAMES[self[:warning_issued]] || self[:warning_issued]
  end

  def warning_issued=(value)
    code = case value
           when Integer then value
           when String, Symbol then WARNINGS[value.to_s]
           end
    raise ArgumentError, "'#{value}' is not a valid warning_issued" if code.nil?

    self[:warning_issued] = code
  end

  WARNINGS.each_key do |name|
    define_method("#{name}_issued?") { warning_issued == name }
  end

  def unsupported?
    end_of_support.past?
  end

  def save
    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) if branch.blank? || end_of_support.nil?

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        SoftwareDeprecationQueries::Insert.call(
          db, branch:, end_of_support:, warning_issued: self[:warning_issued] || 0,
              created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        SoftwareDeprecationQueries::UpdateAll.call(
          db, id:, branch:, end_of_support:, warning_issued: self[:warning_issued] || 0, updated_at: now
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
    return if new_record?

    self.class.write(DELETE_LABEL) { |db| SoftwareDeprecationQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  private

  def mark_persisted!
    @new_record = false
  end
end
