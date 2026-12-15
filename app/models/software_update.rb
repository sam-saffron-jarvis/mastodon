# frozen_string_literal: true

# == Schema Information
#
# Table name: software_updates
#
#  id             :bigint(8)        not null, primary key
#  end_of_support :date
#  release_notes  :string           default(""), not null
#  type           :integer          default("patch"), not null
#  urgent         :boolean          default(FALSE), not null
#  version        :string           not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#
# Plain ActiveModel replacement for the retired SoftwareUpdate ActiveRecord
# model. All SQL is in SoftwareUpdateQueries.
class SoftwareUpdate
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  TYPES = { 'patch' => 0, 'minor' => 1, 'major' => 2 }.freeze
  TYPE_NAMES = TYPES.invert.freeze

  INSERT_LABEL = 'SoftwareUpdateQueries::Insert'.freeze
  UPSERT_LABEL = 'SoftwareUpdateQueries::Upsert'.freeze
  DELETE_LABEL = 'SoftwareUpdateQueries::Delete'.freeze

  attribute :id, :integer, limit: 8
  attribute :end_of_support, ActiveModel::Type::Date.new
  attribute :release_notes, :string, default: ''
  attribute :type, :integer, default: 0
  attribute :urgent, :boolean, default: false
  attribute :version, :string
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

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

    def recorded_notices
      read { |db| SoftwareUpdateQueries::All.call(db) }.map { |row| from_row(row) }
    end

    def notices_for_versions(versions)
      return [] if versions.empty?

      read { |db| SoftwareUpdateQueries::ByVersions.call(db, versions: versions.map(&:to_s)) }.map { |row| from_row(row) }
    end

    def recorded_versions_among(versions)
      return [] if versions.empty?

      read { |db| SoftwareUpdateQueries::KnownVersions.call(db, versions: versions.map(&:to_s)) }
    end

    def clear_unlisted_notices!(versions)
      write('SoftwareUpdateQueries::DeleteByVersionsNot') do |db|
        SoftwareUpdateQueries::DeleteByVersionsNot.call(db, versions: versions.map(&:to_s))
      end
    end

    def count
      read { |db| SoftwareUpdateQueries::Count.call(db) }
    end

    def by_version
      recorded_notices.sort_by(&:gem_version)
    end

    def urgent_by_version
      read { |db| SoftwareUpdateQueries::Urgent.call(db) }.map { |row| from_row(row) }.sort_by(&:gem_version)
    end

    def check_enabled?
      Rails.configuration.x.mastodon.software_update_url.present?
    end

    def pending_to_a
      return [] unless check_enabled?

      recorded_notices.select(&:pending?)
    end

    def pending?
      pending_to_a.present?
    end

    def urgent_pending?
      pending_to_a.any?(&:urgent?)
    end

    def find(id)
      row = read { |db| SoftwareUpdateQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find SoftwareUpdate with 'id'=#{id.inspect}")
    end

    def store_notices(rows)
      now = Time.now.utc
      rows.map do |row|
        attrs = row.to_h.symbolize_keys
        code = attrs[:type].is_a?(String) ? TYPES[attrs[:type]] : (attrs[:type] || 0)
        result = write(UPSERT_LABEL) do |db|
          SoftwareUpdateQueries::Upsert.call(
            db, end_of_support: attrs[:end_of_support], release_notes: attrs[:release_notes].to_s,
                type: code, urgent: attrs[:urgent] ? true : false, version: attrs[:version].to_s,
                created_at: now, updated_at: now
          )
        end
        from_row(result)
      end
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
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def type
    TYPE_NAMES[self[:type]] || self[:type]
  end

  def type=(value)
    code = case value
           when Integer then value
           when String, Symbol then TYPES[value.to_s]
           end
    raise ArgumentError, "'#{value}' is not a valid type" if code.nil?

    self[:type] = code
  end

  TYPES.each_key do |name|
    define_method("#{name}_type?") { type == name }
  end

  def ==(other)
    equal?(other) || (other.instance_of?(self.class) && id.present? && other.id == id)
  end
  alias eql? ==

  def hash = id ? [self.class, id].hash : super
  def urgent? = urgent == true

  def gem_version
    Gem::Version.new(version)
  end

  def outdated?
    runtime_version >= gem_version
  end

  def pending?
    gem_version > runtime_version
  end

  def unsupported?
    end_of_support&.past?
  end

  def save
    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) if version.blank?

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      SoftwareUpdateQueries::Insert.call(
        db, end_of_support:, release_notes: release_notes.to_s, type: self[:type] || 0,
            urgent: urgent? ? true : false, version: version.to_s, created_at: now, updated_at: now
      )
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def delete
    return if new_record?

    self.class.write(DELETE_LABEL) { |db| SoftwareUpdateQueries::Delete.call(db, id:) }
    @new_record = true
    @destroyed = true
    self
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def runtime_version
    Mastodon::Version.gem_version
  end
end
