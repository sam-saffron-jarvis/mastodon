# frozen_string_literal: true

# == Schema Information
#
# Table name: report_notes
#
#  id         :bigint(8)        not null, primary key
#  content    :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  report_id  :bigint(8)        not null
#

class ReportNote
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations
  extend ActiveModel::Naming

  CONTENT_SIZE_LIMIT = 2_000

  INSERT_LABEL = 'ReportNoteQueries::Insert'.freeze
  UPDATE_LABEL = 'ReportNoteQueries::Update'.freeze
  DELETE_LABEL = 'ReportNoteQueries::Delete'.freeze
  DELETE_BY_REPORT_LABEL = 'ReportNoteQueries::DeleteByReportId'.freeze

  attribute :id, :integer, limit: 8
  attribute :content, :string
  attribute :account_id, :integer, limit: 8
  attribute :report_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :content, presence: true, length: { maximum: CONTENT_SIZE_LIMIT }
  validates :account_id, presence: true, unless: -> { @account&.new_record? }
  validates :report_id, presence: true, unless: -> { @report&.new_record? }

  class Collection
    def initialize(report_id)
      @report_id = report_id
    end

    def chronological
      ReportNote.for_report(@report_id)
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

    def for_report(report_id)
      read { |db| ReportNoteQueries::ByReportId.call(db, report_id:) }.map { |row| from_row(row) }
    end

    def authored_by(account_id)
      read { |db| ReportNoteQueries::ByAccountId.call(db, account_id:) }.map { |row| from_row(row) }
    end

    def delete_for_report(report_id)
      write(DELETE_BY_REPORT_LABEL) { |db| ReportNoteQueries::DeleteByReportId.call(db, report_id:) }
    end

    def for_report_review(report_id)
      read { |db| ReportNoteQueries::ForReportReview.call(db, report_id:) }.map do |row|
        instantiate(row.note).tap { |note| note.account = Account.instantiate(row.author) }
      end
    end

    def find(id)
      row = read { |db| ReportNoteQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find ReportNote with 'id'=#{id.inspect}")
    end

    def count
      read { |db| ReportNoteQueries::Count.call(db) }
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
    remove_instance_variable(:@account) if instance_variable_defined?(:@account)
    remove_instance_variable(:@report) if instance_variable_defined?(:@report)
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(value)
    remember_association(:account, value)
    @account = value
    self.account_id = value&.id
  end

  def report
    return @report if defined?(@report)

    @report = Report.lookup(report_id)
  end

  def report=(value)
    remember_association(:report, value)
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

    row = ApplicationRecord.transaction(requires_new: true) do
      persist_assigned_association(:account, :account_id) if account_id.nil?
      persist_assigned_association(:report, :report_id) if report_id.nil?
      now = Time.now.utc
      saved = if new_record?
                self.class.write(INSERT_LABEL) do |db|
                  ReportNoteQueries::Insert.call(db, content: content.to_s, account_id:, report_id:, created_at: now, updated_at: now)
                end
              else
                self.class.write(UPDATE_LABEL) do |db|
                  ReportNoteQueries::Update.call(db, id:, content: content.to_s, account_id:, report_id:, updated_at: now)
                end
              end
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find ReportNote with 'id'=#{id.inspect}" unless saved

      Report.touch(saved.report_id)
      saved
    end
    assign_row(row)
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| ReportNoteQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'ReportNote was not destroyed')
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

  def assign_row(row)
    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    @destroyed = false
  end
end
