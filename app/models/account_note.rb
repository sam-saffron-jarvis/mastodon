# frozen_string_literal: true

# == Schema Information
#
# Table name: account_notes
#
#  id                :bigint(8)        not null, primary key
#  comment           :text             not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#  target_account_id :bigint(8)        not null
#
class AccountNote
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations
  extend ActiveModel::Naming

  COMMENT_SIZE_LIMIT = 2_000

  INSERT_LABEL = 'AccountNoteQueries::Insert'.freeze
  UPDATE_LABEL = 'AccountNoteQueries::Update'.freeze
  DELETE_LABEL = 'AccountNoteQueries::Delete'.freeze
  DELETE_BY_IDS_LABEL = 'AccountNoteQueries::DeleteByIds'.freeze
  MOVE_BATCH_SIZE = 1_000

  attribute :id, :integer, limit: 8
  attribute :comment, :string, default: ''
  attribute :account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :account_id, presence: true, unless: -> { @account&.new_record? }
  validates :target_account_id, presence: true, unless: -> { @target_account&.new_record? }
  validates :comment, length: { maximum: COMMENT_SIZE_LIMIT }
  validate :validate_account_uniqueness

  class Collection
    def initialize(account_id:, target_account_id:)
      @account_id = account_id
      @target_account_id = target_account_id
    end

    def where(target_account:)
      raise ArgumentError, 'target already specified' if @target_account_id

      self.class.new(account_id: @account_id, target_account_id: target_account.id)
    end

    def exists? = !note.nil?
    def sole = Array(note).sole

    private

    def note
      raise ArgumentError, 'an account and target account are required' unless @account_id && @target_account_id

      AccountNote.find_pair(@account_id, @target_account_id)
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      attrs = attributes.to_h.transform_keys(&:to_s)
      record = new(attrs.slice(*attribute_names))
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

    def find(id)
      row = read { |db| AccountNoteQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountNote with 'id'=#{id.inspect}")
    end

    def find_pair(account_id, target_account_id)
      row = read { |db| AccountNoteQueries::FindPair.call(db, account_id:, target_account_id:) }
      from_row(row) if row
    end

    def comments_for_targets(account_id, target_account_ids)
      ids = Array(target_account_ids).filter_map { |id| Account.cast_id(id) }
      return {} if ids.empty?

      rows = read { |db| AccountNoteQueries::CommentsForTargets.call(db, account_id:, target_account_ids: ids) }
      rows.to_h { |row| [row.target_account_id, { comment: row.comment }] }
    end

    def write_private_comment!(account:, target_account:, comment:)
      note = find_pair(account.id, target_account.id)
      return note&.destroy if comment.blank?

      note ||= new(account:, target_account:)
      note.change_comment!(comment)
    end

    def create_for!(account_id:, target_account_id:, comment:)
      create!(account_id:, target_account_id:, comment:)
    end

    def exists_between?(account_id, target_account_id)
      !read { |db| AccountNoteQueries::ExistsPair.call(db, account_id:, target_account_id:) }.nil?
    end

    # MoveWorker consumes one page at a time. Page by note ID to avoid
    # skipping a note when someone deletes an earlier row between reads.
    def each_targeted_note(target_account_id)
      after_id = nil
      loop do
        rows = read do |db|
          if after_id
            AccountNoteQueries::TargetedNotesPage.variant(:after).call(db, target_account_id:, limit: MOVE_BATCH_SIZE, after_id:)
          else
            AccountNoteQueries::TargetedNotesPage.call(db, target_account_id:, limit: MOVE_BATCH_SIZE)
          end
        end
        rows.each { |row| yield from_row(row), row.author_locale }
        break if rows.size < MOVE_BATCH_SIZE

        after_id = rows.last.id
      end
    end

    def delete_links_for_account(account_id)
      write(DELETE_BY_IDS_LABEL) do |db|
        ids = AccountNoteQueries::TouchingAccountIds.call(db, account_id:)
        AccountNoteQueries::DeleteByIds.call(db, ids:) unless ids.empty?
      end
    end

    def reassign_outgoing!(old_account_id, new_account_id)
      reassign!(AccountNoteQueries::OutgoingIds, AccountNoteQueries::ReassignOwner, old_account_id, new_account_id)
    end

    def reassign_incoming!(old_account_id, new_account_id)
      reassign!(AccountNoteQueries::IncomingIds, AccountNoteQueries::ReassignTarget, old_account_id, new_account_id)
    end

    def create!(attributes = {})
      new(attributes).save!
    end

    def where(account_id:, target_account_id: nil)
      Collection.new(account_id:, target_account_id:)
    end

    def find_by(account: nil, target_account: nil, account_id: account&.id, target_account_id: target_account&.id)
      find_pair(account_id, target_account_id)
    end

    def invalidate_relationship_cache(account_id, target_account_id)
      Rails.cache.delete(['relationships', account_id, target_account_id])
      Rails.cache.delete(['relationships', target_account_id, account_id])
    end

    private

    def reassign!(ids_query, update_query, old_account_id, new_account_id)
      ids = read { |db| ids_query.call(db, account_id: old_account_id) }
      ids.each do |id|
        Account.translate_errors do
          Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
            row = update_query.call(db, id:, old_account_id:, new_account_id:, now: Time.current.floor(6))
            if row
              transaction.after_commit { invalidate_relationship_cache(row.account_id, row.target_account_id) }
            end
          end
        end
      rescue Mastodon::Persistence::RecordNotUnique
        # The note on the survivor takes precedence; keep the duplicate untouched.
        next
      end
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    @original_values = tracked_values
    assign_attributes(attributes) if attributes
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def account_id=(value)
    previous_id = account_id
    self[:account_id] = value
    remove_instance_variable(:@account) if defined?(@account) && previous_id != account_id
  end

  def target_account_id=(value)
    previous_id = target_account_id
    self[:target_account_id] = value
    remove_instance_variable(:@target_account) if defined?(@target_account) && previous_id != target_account_id
  end

  def changed? = @original_values != tracked_values

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(value)
    remember_association(:account, value)
    self.account_id = value&.id
    @account = value
  end

  def target_account
    return @target_account if defined?(@target_account)

    @target_account = target_account_id && Account.find_by(id: target_account_id)
  end

  def target_account=(value)
    remember_association(:target_account, value)
    self.target_account_id = value&.id
    @target_account = value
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

    persist_assigned_association(:account, :account_id) if account_id.nil?
    persist_assigned_association(:target_account, :target_account_id) if target_account_id.nil?
    return self if persisted? && !changed?

    now = Time.now.utc.floor(6)
    row = if new_record?
            self.class.write(INSERT_LABEL) do |db|
              AccountNoteQueries::Insert.call(db, comment: comment.to_s, account_id:, target_account_id:, created_at: now, updated_at: now)
            end
          else
            self.class.write(UPDATE_LABEL) do |db|
              AccountNoteQueries::Update.call(db, id:, comment: comment.to_s, account_id:, target_account_id:, updated_at: now)
            end
          end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountNote with 'id'=#{id.inspect}" unless row

    assign_row(row)
    self.class.invalidate_relationship_cache(account_id, target_account_id)
    self
  end

  def change_comment!(comment)
    self.comment = comment
    save! if changed?
    self
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| AccountNoteQueries::Delete.call(db, id:) }
    @destroyed = true
    self.class.invalidate_relationship_cache(account_id, target_account_id)
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'AccountNote was not destroyed')
  end

  def reload(*)
    row = self.class.read { |db| AccountNoteQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountNote with 'id'=#{id.inspect}" unless row

    assign_row(row)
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

  def validate_account_uniqueness
    return if account_id.nil? || target_account_id.nil?

    exists = if new_record?
               self.class.read { |db| AccountNoteQueries::ExistsPair.call(db, account_id:, target_account_id:) }
             else
               self.class.read { |db| AccountNoteQueries::ExistsPairExcept.call(db, account_id:, target_account_id:, except_id: id.to_i) }
             end
    errors.add(:account_id, :taken) if exists
  end

  def tracked_values = [account_id, target_account_id, comment&.dup]

  def mark_persisted!
    @new_record = false
    @original_values = tracked_values
  end

  def assign_row(row)
    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    @destroyed = false
    @original_values = tracked_values
  end
end
