# frozen_string_literal: true

# == Schema Information
#
# Table name: collection_reports
#
#  id            :bigint(8)        not null, primary key
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  collection_id :bigint(8)        not null
#  report_id     :bigint(8)        not null
#
# Plain ActiveModel replacement for the retired CollectionReport AR model.
class CollectionReport
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  INSERT_LABEL = 'CollectionReportQueries::Insert'.freeze
  DELETE_LABEL = 'CollectionReportQueries::Delete'.freeze
  DELETE_BY_REPORT_LABEL = 'CollectionReportQueries::DeleteByReportId'.freeze

  attribute :id, :integer, limit: 8
  attribute :collection_id, :integer, limit: 8
  attribute :report_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validate :validate_associations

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

    def links_for_report(report_id)
      read { |db| CollectionReportQueries::ByReportId.call(db, report_id:) }.map { |row| from_row(row) }
    end

    def delete_for_report(report_id)
      write(DELETE_BY_REPORT_LABEL) { |db| CollectionReportQueries::DeleteByReportId.call(db, report_id:) }
    end

    def find(id)
      row = read { |db| CollectionReportQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find CollectionReport with 'id'=#{id.inspect}")
    end

    def attach!(report_id:, collection_id:)
      row = read { |db| CollectionReportQueries::FindByCollectionAndReport.call(db, collection_id:, report_id:) }
      row ? from_row(row) : create!(collection_id:, report_id:)
    end

    # The development data task still passes actual records.
    def find_or_create_by!(collection:, report:)
      attach!(collection_id: collection.id, report_id: report.id)
    end

    def count
      read { |db| CollectionReportQueries::Count.call(db) }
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
    @collection = nil
    @report = nil
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def collection
    return nil if collection_id.nil?

    @collection ||= ::Collection.find_by(id: collection_id)
  end

  def collection=(value)
    @collection = value
    self.collection_id = value&.id
  end

  def report
    return nil if report_id.nil?

    @report ||= Report.lookup(report_id)
  end

  def report=(value)
    @report = value
    self.report_id = value&.id
  end

  def save
    return false unless valid?

    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      CollectionReportQueries::Insert.call(db, collection_id:, report_id:, created_at: now, updated_at: now)
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| CollectionReportQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'CollectionReport was not destroyed')
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def to_param
    id&.to_s
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def validate_associations
    errors.add(:collection_id, :blank) if collection_id.nil?
    errors.add(:report_id, :blank) if report_id.nil?
  end
end
