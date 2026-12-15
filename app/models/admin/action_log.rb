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
      include Enumerable

      def initialize(parts: [], binds: {}, order_part: :order_id_desc, limit_value: nil, target_records: nil)
        @parts = parts.dup
        @binds = binds.dup
        @order_part = order_part
        @limit_value = limit_value
        @target_records = target_records
      end

      def where(conditions = {})
        attrs = conditions.to_h.symbolize_keys
        dup_collection.tap do |c|
          target_records = attrs.delete(:target_records)
          if target_records
            c.instance_variable_set(:@target_records, Array(target_records))
          end
          attrs.each do |key, value|
            case key
            when :id
              if value.is_a?(Array)
                c.parts << :ids
                c.binds[:ids] = value.map(&:to_i)
              else
                c.parts << :id
                c.binds[:id] = value.to_i
              end
            when :account_id
              c.parts << :account_id
              c.binds[:account_id] = value.to_i
            when :target_type
              if value.is_a?(Array)
                c.parts << :target_types
                c.binds[:target_types] = value.map(&:to_s)
              else
                c.parts << :target_type
                c.binds[:target_type] = value.to_s
              end
            when :target_id
              c.parts << :target_id
              c.binds[:target_id] = value.to_i
            when :action
              c.parts << :action
              c.binds[:action] = value.to_s
            when :human_identifier
              c.parts << :human_identifier
              c.binds[:human_identifier] = value.to_s
            when :moderation_subscription_id
              if value.nil?
                c.parts << :moderation_subscription_not_null
              else
                c.parts << :moderation_subscription_id
                c.binds[:moderation_subscription_id] = value.to_i
              end
            else
              raise ArgumentError, "unsupported Admin::ActionLog condition #{key.inspect}"
            end
          end
        end
      end

      def not(conditions = {})
        attrs = conditions.to_h.symbolize_keys
        raise ArgumentError, "unsupported Admin::ActionLog negation #{attrs.inspect}" unless attrs.keys == [:moderation_subscription_id] && attrs[:moderation_subscription_id].nil?

        dup_collection.tap { |c| c.parts << :moderation_subscription_not_null }
      end

      def merge!(other)
        raise ArgumentError, 'Admin::ActionLog merge requires a collection' unless other.is_a?(Collection)

        @parts.concat(other.parts)
        @binds.merge!(other.binds)
        @order_part = other.order_part if other.order_part
        @limit_value = other.limit_value if other.limit_value
        @target_records = other.target_records if other.target_records
        self
      end

      def order(ordering = {})
        key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
        part = key.to_sym == :id && dir.to_s == 'asc' ? :order_id_asc : :order_id_desc
        dup_collection.tap { |c| c.instance_variable_set(:@order_part, part) }
      end

      def limit(value)
        dup_collection.tap { |c| c.instance_variable_set(:@limit_value, value.to_i) }
      end

      def includes(*) = self
      def preload(*) = self
      def references(*) = self
      def reorder(*) = self

      def page(number = 1, per: Kaminari.config.default_per_page)
        Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
      end

      def find(id)
        record = ActionLog.find(id)
        matches_conditions?(record) ? record : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Admin::ActionLog with 'id'=#{id.inspect}")
      end

      def find_each(&block)
        return enum_for(:find_each) unless block

        to_a.each(&block)
      end

      def destroy_all
        if @parts == [:account_id] && @target_records.nil?
          ActionLog.write(ActionLog::DELETE_BY_ACCOUNT_LABEL) do |db|
            ActionLogQueries::DeleteByAccountId.call(db, account_id: @binds[:account_id])
          end
        else
          to_a.each(&:destroy)
        end
      end
      alias delete_all destroy_all

      def to_a
        parts = @parts.dup
        binds = @binds.dup
        parts << @order_part if @order_part
        parts << :limit if @limit_value
        binds[:limit] = @limit_value if @limit_value
        rows = ActionLog.read { |db| ActionLogQueries::Collection.variant(*parts.uniq).call(db, **binds) }
        records = rows.map { |row| ActionLog.from_row(row) }
        if @target_records
          records.select! do |record|
            @target_records.any? { |t| record.target_type == t.class.name && record.target_id == t.id }
          end
        end
        records
      end
      alias to_ary to_a

      def each(&block)
        return to_a.each unless block

        to_a.each(&block)
      end

      def empty? = to_a.empty?
      def size = to_a.size
      alias length size
      def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
      alias async_count count
      def first(*args) = to_a.first(*args)
      def last(*args) = to_a.last(*args)
      def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }

      protected

      attr_reader :parts, :binds, :order_part, :limit_value, :target_records

      private

      def dup_collection
        Collection.new(parts: @parts, binds: @binds, order_part: @order_part, limit_value: @limit_value, target_records: @target_records)
      end

      def matches_conditions?(record)
        return false if @target_records && !@target_records.any? { |t| record.target_type == t.class.name && record.target_id == t.id }

        @parts.all? do |part|
          case part
          when :account_id then record.account_id == @binds[:account_id]
          when :target_type then record.target_type == @binds[:target_type]
          when :target_types then @binds[:target_types].include?(record.target_type)
          when :target_id then record.target_id == @binds[:target_id]
          when :action then record[:action] == @binds[:action]
          when :human_identifier then record.human_identifier == @binds[:human_identifier]
          when :moderation_subscription_not_null then !record.moderation_subscription_id.nil?
          else true
          end
        end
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

      def all
        Collection.new
      end
      alias unscoped all

      def latest
        Collection.new
      end

      def where(conditions = {})
        Collection.new.where(conditions)
      end

      def select(*columns)
        raise ArgumentError, 'Admin::ActionLog.select supports :account_id only' unless columns == [:account_id]

        all.pluck(:account_id).uniq
      end

      def find(id)
        row = read { |db| ActionLogQueries::Find.call(db, id:) }
        row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Admin::ActionLog with 'id'=#{id.inspect}")
      end

      def find_by(attributes)
        where(attributes).first
      end

      def find_by!(attributes)
        find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Admin::ActionLog")
      end

      def last
        all.order(id: :desc).limit(1).first
      end

      def pluck(*columns) = all.pluck(*columns)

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
      @account = nil
      @target_key = nil
      @target = nil
      @moderation_subscription = nil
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

    attr_writer :moderation_subscription

    def account
      return @account if defined?(@account) && @account
      return nil if account_id.nil?

      @account = Account.find_by(id: account_id)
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
      return @moderation_subscription if defined?(@moderation_subscription) && @moderation_subscription
      return nil if moderation_subscription_id.nil?
      return nil unless defined?(ModerationSubscription) && ModerationSubscription.respond_to?(:find_by)

      @moderation_subscription = ModerationSubscription.find_by(id: moderation_subscription_id)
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
