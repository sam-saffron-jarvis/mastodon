# frozen_string_literal: true

# == Schema Information
#
# Table name: status_pins
#
#  id         :bigint(8)        not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  status_id  :bigint(8)        not null
#
class StatusPin
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :account_id, I
  attribute :status_id, I
  attribute :created_at, T
  attribute :updated_at, T

  validates_with StatusPinValidator

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def preload_account(record)
    @account = record
    self
  end

  def status
    return @status if defined?(@status)

    @status = status_id && Status.find_by(id: status_id)
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def preload_status(record)
    @status = record
    self
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountStatusPins.call(db) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindStatusPin.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find StatusPin with 'id'=#{id.inspect}"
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

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      return super if attrs.keys == [:id]

      attrs[:account_id] = attrs.delete(:account)&.id if attrs.key?(:account)
      attrs[:status_id] = attrs.delete(:status)&.id if attrs.key?(:status)
      query = case attrs.keys.sort
              when %i(account_id status_id) then StatusGraphQueries::StatusPinPair
              when [:status_id] then StatusGraphQueries::StatusPinByStatus
              when [:account_id] then StatusGraphQueries::StatusPinByAccount
              else raise ArgumentError, "Unsupported StatusPin condition: #{attributes.inspect}"
              end
      binds = attrs.transform_values { |value| cast_id(value) }
      return if binds.value?(nil)

      row = read { |db| query.call(db, **binds) }
      row && instantiate(row.to_h)
    end

    def exists?(attributes)
      find_by(attributes).present?
    end

    class IdList < Array
      def select(*columns, &block)
        return super(&block) if block || columns.empty?

        self
      end
    end

    class Pins
      include Enumerable

      def initialize(account_id)
        @account_id = account_id
      end

      def each(&block)
        return to_a.each unless block

        to_a.each(&block)
      end

      def to_a
        @to_a ||= StatusPin.read { |db| StatusGraphQueries::StatusPinsByAccount.call(db, account_id: @account_id) }
          .map { |row| StatusPin.instantiate(row.to_h.stringify_keys) }
      end
      alias to_ary to_a

      def select(*columns, &block)
        return to_a.select(&block) if block || columns.empty?

        IdList.new(to_a.map(&columns.first))
      end

      def count(*args, &block) = args.any? || block ? to_a.count(*args, &block) : to_a.size
      def exists?(conditions = nil)
        return !to_a.empty? if conditions.nil?

        attrs = conditions.to_h.symbolize_keys
        if attrs.key?(:status)
          value = attrs.delete(:status)
          attrs[:status_id] = value.respond_to?(:id) ? value.id : value
        end
        if attrs.key?(:account)
          value = attrs.delete(:account)
          attrs[:account_id] = value.respond_to?(:id) ? value.id : value
        end
        to_a.any? { |pin| attrs.all? { |key, value| pin.public_send(key) == value } }
      end
      def reorder(*) = self
      def find_each(&block) = to_a.each(&block)

      def empty? = to_a.empty?
      def size = to_a.size
      def first(*) = to_a.first(*)
      def last(*) = to_a.last(*)
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      return Pins.new(attrs[:account_id]) if attrs.keys == [:account_id]
      return Status::Collection.new { [find_by(attrs)].compact } if attrs.keys.sort == %i(account_id status_id)

      raise ArgumentError, "Unsupported StatusPin condition: #{attributes.inspect}"
    end
  end

  class PinnedStatuses < Status::Collection
    def initialize(account)
      @account = account
      super() do
        next [] unless @account.persisted?

        Status.read { |db| StatusGraphQueries::PinnedStatusesForAccount.call(db, account_id: @account.id) }
          .map do |row|
            status = Status.instantiate(row.to_h)
            status.preload_account(@account) if status.account_id == @account.id
            status
          end
      end
    end

    def <<(*statuses)
      StatusPin.write do
        statuses.flatten.each do |status|
          next if StatusPin.exists?(account: @account, status: status)

          StatusPin.create!(account: @account, status: status)
        end
      end
      @to_a = nil
      self
    end
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    self.class.write do |db|
      persist_belongs_to_records!([@account, @status])
      self.account_id = @account.id if @account&.id
      self.status_id = @status.id if @status&.id
      next false if validate && !valid_with_locked_status?(db)

      row = if new_record?
              StatusGraphQueries::InsertStatusPin.call(db, account_id: account_id, status_id: status_id, created_at: created_at.getutc.floor(6), updated_at: updated_at.getutc.floor(6))
            else
              StatusGraphQueries::UpdateStatusPin.call(db, id: id, account_id: account_id, status_id: status_id, updated_at: updated_at.getutc.floor(6))
            end
      next false unless row

      assign_attributes(row.to_h)
      mark_persisted
      true
    end
  end

  def update_attribute(name, value)
    raise ArgumentError, 'Unsupported status pin column' unless %w(account_id status_id).include?(name.to_s)

    public_send(:"#{name}=", value)
    remove_instance_variable(:@account) if defined?(@account) && name.to_sym == :account_id
    remove_instance_variable(:@status) if defined?(@status) && name.to_sym == :status_id
    save(validate: false)
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def destroy
    if persisted?
      self.class.write { |db| StatusGraphQueries::DeleteStatusPin.call(db, id: id) }
      invalidate_cleanup_info
    end
    mark_destroyed
    self
  end

  alias destroy! destroy

  private

  def valid_with_locked_status?(db)
    unless account
      errors.add(:account, :required)
      return false
    end

    # Serialize local pin-limit checks for the owner across different posts.
    StatusGraphQueries::LockPinOwner.call(db, id: account_id) if account_local?
    row = StatusGraphQueries::LockStatus.call(db, id: status_id) if status_id
    if row.nil? || row.deleted_at
      errors.add(:status, :required)
      return false
    end

    preload_status(Status.instantiate(row.to_h))
    valid?
  end

  def invalidate_cleanup_info
    return unless account_matches_status_account? && account_local?

    account.statuses_cleanup_policy&.invalidate_last_inspected(status, :unpin)
  end

  def account_matches_status_account?
    account_id == status&.account_id
  end

  def account_local?
    !!account&.local?
  end
end
