# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_action_logs
#
#  id                         :bigint(8)        not null, primary key
#  action                     :string           default(""), not null
#  human_identifier           :string
#  permalink                  :string
#  recorded_changes           :jsonb
#  recorded_changes_format    :string
#  route_param                :string
#  target_type                :string
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  account_id                 :bigint(8)        not null
#  moderation_subscription_id :bigint(8)
#  target_id                  :bigint(8)
#
# Plain ActiveModel replacement for the retired Admin::ActionLog AR model.
module Admin
  class ActionLog
    include ActiveModel::Model
    include ActiveModel::Attributes
    extend ActiveModel::Naming

    LOG_ATTRIBUTES = %i(usable trendable listable).freeze

    ID_TARGET_TYPES = %w(
      Account AccountWarning Announcement Appeal CanonicalEmailBlock Collection CustomEmoji
      DomainBlock EmailDomainBlock IpBlock ModerationSubscription Relay Report Status Tag
      TermsOfService UnavailableDomain User UserRole UsernameBlock
    ).freeze
    private_constant :ID_TARGET_TYPES

    INSERT_LABEL = 'Admin::ActionLogQueries::Insert'.freeze
    DELETE_LABEL = 'Admin::ActionLogQueries::Delete'.freeze
    DELETE_BY_ACCOUNT_LABEL = 'Admin::ActionLogQueries::DeleteByAccountId'.freeze

    attribute :id, :integer, limit: 8
    attribute :account_id, :integer, limit: 8
    attribute :action, :string, default: ''
    attribute :human_identifier, :string
    attribute :permalink, :string
    attribute :recorded_changes
    attribute :recorded_changes_format, :string
    attribute :route_param, :string
    attribute :target_type, :string
    attribute :target_id, :integer, limit: 8
    attribute :moderation_subscription_id, :integer, limit: 8
    attribute :created_at, ActiveModel::Type::DateTime.new
    attribute :updated_at, ActiveModel::Type::DateTime.new

    validates :account_id, presence: true

    class Collection
      def initialize(action:, target:)
        @action = action
        @target = target
      end

      def count
        parts = []
        binds = {}
        unless @action.nil?
          parts << :matching_action
          binds[:action] = @action.to_s
        end
        if @target
          parts << :specific_target
          binds[:target_type] = @target.class.respond_to?(:polymorphic_name) ? @target.class.polymorphic_name : @target.class.name
          binds[:target_id] = @target.id
        end
        ActionLog.read { |db| ActionLogQueries::CountMatching.variant(*parts).call(db, **binds) }
      end
    end

    class << self
      def i18n_scope = :activerecord

      def model_name
        @model_name ||= ActiveModel::Name.new(self, nil, 'Admin::ActionLog')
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

      def where(action: nil, target: nil)
        Collection.new(action:, target:)
      end

      def for_display(db, rows)
        return [] if rows.empty?

        accounts = AccountQueries::FindMany.call(db, ids: rows.map(&:account_id).uniq).to_h do |row|
          account = Account.instantiate(row.account_attributes)
          [account.id, account]
        end
        subscriptions = ModerationSubscriptionQueries::ForAuditEntries.call(db, ids: rows.filter_map(&:moderation_subscription_id).uniq)
        rows.map do |row|
          from_row(row).tap do |log|
            log.preload_actor(accounts[row.account_id])
            subscription = subscriptions[row.moderation_subscription_id]
            log.preload_subscription(subscription && ModerationSubscription.from_row(subscription))
          end
        end
      end

      def auditable_accounts
        read { |db| ActionLogQueries::Actors.call(db) }
      end

      def delete_for_account(account_id)
        write(DELETE_BY_ACCOUNT_LABEL) { |db| ActionLogQueries::DeleteByAccountId.call(db, account_id:) }
      end

      def find(id)
        row = read { |db| ActionLogQueries::Find.call(db, id:) }
        row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Admin::ActionLog with 'id'=#{id.inspect}")
      end

      def find_by(target_type:, target_id:)
        row = read { |db| ActionLogQueries::LatestForTarget.call(db, target_type:, target_id:) }
        row && from_row(row)
      end

      def last
        row = read { |db| ActionLogQueries::Latest.call(db) }
        row && from_row(row)
      end

      def pluck(*columns)
        rows = read { |db| ActionLogQueries::Rows.call(db) }
        rows.map do |row|
          values = columns.map do |column|
            column.to_sym == :recorded_changes ? from_row(row).recorded_changes : row.public_send(column)
          end
          values.size == 1 ? values.first : values
        end
      end

      def count
        read { |db| ActionLogQueries::Count.call(db) }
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
      @target_key = nil
      @target = nil
      remove_instance_variable(:@moderation_subscription) if instance_variable_defined?(:@moderation_subscription)
      self
    end

    def [](attribute)
      @attributes.fetch_value(attribute.to_s)
    end

    def []=(attribute, value)
      _write_attribute(attribute.to_s, value)
    end

    def action
      raw = self[:action]
      raw.present? ? raw.to_sym : raw
    end

    def action=(value)
      self[:action] = value.to_s
    end

    def recorded_changes
      raw = self[:recorded_changes]
      return nil if raw.nil?
      return raw if raw.is_a?(Hash)

      raw.to_s.empty? ? {} : ActiveSupport::JSON.decode(raw)
    end

    def recorded_changes=(value)
      self[:recorded_changes] = if value.nil? || value.is_a?(String)
                                  value
                                else
                                  ActiveSupport::JSON.encode(value)
                                end
    end

    LOG_ATTRIBUTES.each do |key|
      define_method(key) { recorded_changes&.[](key.to_s) }
      define_method(:"#{key}=") do |value|
        changes = recorded_changes || {}
        self.recorded_changes = changes.merge(key.to_s => value)
      end
    end

    def account
      return @account if defined?(@account)
      return nil if account_id.nil?

      @account = Account.find_by(id: account_id)
    end

    def preload_actor(record)
      @account = record
      self
    end

    def account=(value)
      @account = value
      self.account_id = value&.id
    end

    def target
      key = [target_type, target_id]
      return @target if @target_key == key

      @target = find_target
      @target_key = key
      @target
    end

    def target=(record)
      self.target_type = if record&.class&.respond_to?(:polymorphic_name)
                           record.class.polymorphic_name
                         else
                           record&.class&.name
                         end
      self.target_id = record&.id
      @target_key = [target_type, target_id]
      @target = record
    end

    def moderation_subscription
      return @moderation_subscription if defined?(@moderation_subscription)
      return nil if moderation_subscription_id.nil?
      return nil unless defined?(ModerationSubscription) && ModerationSubscription.respond_to?(:find_by)

      @moderation_subscription = ModerationSubscription.find_by(id: moderation_subscription_id)
    end

    def preload_subscription(record)
      @moderation_subscription = record
      self
    end

    def moderation_subscription=(value)
      @moderation_subscription = value
      self.moderation_subscription_id = value&.id
    end

    def save
      return false unless valid?

      save!
      true
    rescue Mastodon::Persistence::RecordInvalid
      false
    end

    def save!
      @account.save! if @account&.new_record?
      self.account_id = @account.id if @account
      populate_from_target!
      raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

      now = Time.now.utc
      encoded = self[:recorded_changes]
      row = self.class.write(INSERT_LABEL) do |db|
        ActionLogQueries::Insert.call(
          db, account_id:, action: self[:action].to_s, human_identifier:, permalink:,
              recorded_changes: encoded, recorded_changes_format:, route_param:,
              target_type:, target_id:, moderation_subscription_id:, created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
      self
    end

    def update(attributes = {})
      assign_attributes(attributes)
      save
    end

    def update!(attributes = {})
      update(attributes) || raise(Mastodon::Persistence::RecordInvalid.new(self))
    end

    def destroy
      return if new_record? || @destroyed

      self.class.write(DELETE_LABEL) { |db| ActionLogQueries::Delete.call(db, id:) }
      @destroyed = true
      self
    end

    def destroy!
      destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'Admin::ActionLog was not destroyed')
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

    def find_target
      # Domain allows have no model constant. Instance audit entries store a
      # domain in the human identifier because the log's target_id is bigint.
      return Instance.find(human_identifier) if target_type == 'Instance' && human_identifier.present?
      return if target_id.nil?
      return NativeDomainAllow.find(target_id) if target_type == 'DomainAllow'
      return unless ID_TARGET_TYPES.include?(target_type)

      target_type.constantize.find(target_id)
    rescue Mastodon::Persistence::RecordNotFound
      nil
    end

    def mark_persisted!
      @new_record = false
    end

    def populate_from_target!
      record = target
      return unless record

      self.human_identifier = record.to_log_human_identifier if record.respond_to?(:to_log_human_identifier)
      self.route_param = record.to_log_route_param if record.respond_to?(:to_log_route_param)
      self.permalink = record.to_log_permalink if record.respond_to?(:to_log_permalink)
    end
  end
end
