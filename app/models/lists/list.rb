# frozen_string_literal: true

module Lists
  # Native replacement for the retired List Active Record model. It keeps the
  # public contract (fields, enum labels, validations, deletion effects) while
  # every row is read and written through ListQueries.
  class List
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Serialization

    PER_ACCOUNT_LIMIT = 50
    TITLE_LENGTH_LIMIT = 256

    REPLIES_POLICIES = { 'list' => 0, 'followed' => 1, 'none' => 2 }.freeze
    UPDATABLE = %w(title replies_policy exclusive).freeze
    ID_MIN = -(2**63)
    ID_MAX = (2**63) - 1
    private_constant :ID_MIN, :ID_MAX

    attribute :id, :integer, limit: 8
    attribute :account_id, :integer, limit: 8
    attribute :title, :string, default: ''
    attribute :replies_policy, :string, default: 'list'
    attribute :exclusive, :boolean, default: false
    attribute :created_at, :datetime
    attribute :updated_at, :datetime

    # Stock validation order: enum inclusion, belongs_to account presence,
    # title presence/length, then the per-account limit on create only.
    validates :replies_policy, inclusion: { in: REPLIES_POLICIES.keys }
    validate :validate_account_presence
    validates :title, presence: true, length: { maximum: TITLE_LENGTH_LIMIT }
    validate :validate_account_lists_limit, on: :create

    def self.model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'List')
    end

    class << self
      def i18n_scope = :activerecord

      def from_row(row)
        return if row.nil?

        new(attributes_from_row(row))
      end

      def attributes_from_row(row)
        attributes = row.to_h
        policy = attributes[:replies_policy]
        attributes[:replies_policy] = REPLIES_POLICIES.key(policy) if policy.is_a?(Integer)
        attributes
      end

      # Mirrors ActiveRecord's primary-key serialization for find:
      # leading digits are accepted ("6abc" => 6), a purely non-numeric string
      # becomes nil, and an out-of-int8 value is treated as missing.
      def cast_id(value)
        return value if value.is_a?(Integer) && value >= ID_MIN && value <= ID_MAX
        return unless value.is_a?(String)

        int = value.to_i
        return if int.zero? && value != '0' && !value.match?(/\A\s*-?\d+\s*\z/)
        return unless int.between?(ID_MIN, ID_MAX)

        int
      end

      def owned(account_id)
        rows = ListQueries.db { |db| ListQueries::Owned.call(db, account_id:) }
        rows.map { |row| from_row(row) }
      end

      def owned_ids(account_id)
        ListQueries.db { |db| ListQueries::OwnedIds.call(db, account_id:) }
      end

      def owned_count(account_id)
        ListQueries.db { |db| ListQueries::OwnedCount.call(db, account_id:) }
      end

      def exists?(id:)
        normalized = cast_id(id)
        return false unless normalized

        ListQueries.db { |db| ListQueries::FindById.call(db, id: normalized) }.present?
      end

      def count_with_title(title)
        ListQueries.db { |db| ListQueries::CountWithTitle.call(db, title:) }
      end

      def owned_by_title(account_id, title)
        from_row(ListQueries.db { |db| ListQueries::OwnedByTitle.call(db, account_id:, title:) })
      end

      def find_or_create_by_title!(account, title)
        existing = owned_by_title(account.id, title)
        return existing if existing

        create!(account, title:)
      end

      def owned_ids_except_titles(account_id, titles)
        ListQueries.db { |db| ListQueries::OwnedIdsExceptTitles.call(db, account_id:, titles:) }
      end

      def owned_summaries(account_id)
        ListQueries.db { |db| ListQueries::OwnedSummaries.call(db, account_id:) }
      end

      def owned_with_visible_member(account_id, target_id)
        target_id = Account.cast_id(target_id)
        target = ListQueries.db { |db| ListQueries::MembershipTarget.call(db, id: target_id) } if target_id
        raise Mastodon::Persistence::RecordNotFound unless target
        return [] if target.suspended_at && target.id != Account::INSTANCE_ACTOR_ID

        owned_with_member(account_id, target.id)
      end

      def owned_with_member(account_id, target_id)
        rows = ListQueries.db do |db|
          ListQueries::OwnedWithMember.call(db, account_id:, target_id:)
        end
        rows.map { |row| from_row(row) }
      end

      def owned_ids_with_member(account_id, target_id)
        ListQueries.db { |db| ListQueries::OwnedIdsWithMember.call(db, account_id:, target_id:) }
      end

      def find!(id)
        normalized = cast_id(id)
        row = ListQueries.db { |db| ListQueries::FindById.call(db, id: normalized) } if normalized
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find List with 'id'=#{id.inspect}" unless row

        from_row(row)
      end

      def find_owned!(account_id, id)
        normalized = cast_id(id)
        row = ListQueries.db { |db| ListQueries::OwnedById.call(db, account_id:, id: normalized) } if normalized
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find List with 'id'=#{id.inspect}" unless row

        from_row(row)
      end

      def create!(account, attributes = {})
        account.save! if account&.new_record?
        list = new(attributes)
        list.account = account
        raise Mastodon::Persistence::RecordInvalid, list unless list.valid?

        ListQueries.db do |db|
          row = ListQueries::InsertList.call(
            db,
            account_id: account.id,
            title: list.title,
            replies_policy: REPLIES_POLICIES.fetch(list.replies_policy),
            exclusive: list.exclusive,
            now: Time.current.utc
          )
          list.assign_from_row(row)
        end
        list
      end

      def destroy_owned!(account_id, id)
        normalized = cast_id(id)
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find List with 'id'=#{id.inspect}" unless normalized

        deleted = ApplicationRecord.with_connection do |connection|
          # Preserve the lock/read race semantics when opening the transaction,
          # but inherit the caller's isolation when a transaction is already open.
          isolation = :read_committed unless connection.transaction_open?
          ApplicationRecord.transaction(isolation:) do
            list_id = ListQueries.db { |db| ListQueries::LockOwnedId.call(db, account_id:, id: normalized) }
            raise Mastodon::Persistence::RecordNotFound, "Couldn't find List with 'id'=#{id.inspect}" unless list_id

            # Same position as the retired before_destroy hook: Redis feed first,
            # then memberships, then the row. The list lock keeps a concurrent
            # membership insert from being missed by this read-then-delete.
            FeedManager.instance.clean_feeds!(:list, [list_id])

            membership_ids = ListQueries.db { |db| ListQueries::MembershipIdsForList.call(db, list_id:) }
            ListQueries.db do |db|
              membership_ids.each { |membership_id| ListQueries::DeleteMembershipById.call(db, id: membership_id) }
              removed = ListQueries::DeleteList.call(db, list_id:, account_id:)
              raise Mastodon::Persistence::RecordNotDestroyed, 'List deletion did not complete' unless removed == 1
            end
            true
          end
        end
        # Rails can swallow Mastodon::Persistence::Rollback; never let nil report success.
        deleted || raise(Mastodon::Persistence::RecordNotDestroyed, 'List deletion did not complete')
      end

      def local_distribution(account_id, with_accounts: false)
        rows = ListQueries.db do |db|
          ListQueries::LocalDistribution.call(db, account_id:, active_since: User::ACTIVE_DURATION.ago)
        end
        lists = rows.map { |row| from_row(row) }
        preload_accounts(lists) if with_accounts
        lists
      end

      # Match find_in_batches: push ascending IDs in bounded, fresh batches.
      def each_local_distribution_id_batch(account_id, batch_size: 1_000)
        active_since = User::ACTIVE_DURATION.ago
        after_id = nil
        loop do
          ids = ListQueries.db do |db|
            if after_id.nil?
              ListQueries::LocalDistributionIds.call(db, account_id:, active_since:, limit: batch_size)
            else
              ListQueries::LocalDistributionIds.variant(:after).call(db, account_id:, active_since:, limit: batch_size, after_id:)
            end
          end
          break if ids.empty?

          yield ids
          break if ids.size < batch_size

          after_id = ids.last
        end
      end

      def preload_accounts(lists)
        ids = lists.filter_map(&:account_id).uniq
        accounts = Account.where(id: ids).includes(:user).index_by(&:id)
        lists.each { |list| list.instance_variable_set(:@account, accounts[list.account_id]) }
        lists
      end
    end

    def replies_policy=(value)
      super(case value
            when Integer then REPLIES_POLICIES.key(value)
            else value
            end)
    end

    def account
      @account ||= Account.find(account_id) if account_id
    end

    def account=(value)
      @account = value
      self.account_id = value&.id
    end

    def persisted?
      id.present?
    end

    def new_record?
      !persisted?
    end

    # ActiveModel does not infer the :create/:update context from persistence.
    def valid?(context = nil)
      super(context || (new_record? ? :create : :update))
    end

    def ==(other)
      other.is_a?(self.class) && id.present? && id == other.id
    end
    alias eql? ==

    def hash
      [self.class, id].hash
    end

    def save!
      @account.save! if @account&.new_record?
      self.account_id = @account.id if @account
      raise Mastodon::Persistence::RecordInvalid, self unless valid?

      if new_record?
        ListQueries.db do |db|
          row = ListQueries::InsertList.call(
            db,
            account_id:,
            title:,
            replies_policy: REPLIES_POLICIES.fetch(replies_policy),
            exclusive:,
            now: Time.current.utc
          )
          assign_from_row(row)
        end
      end
      self
    end

    def update!(attributes)
      candidate = self.class.new(attributes_from_database.merge(normalize_attributes(attributes)))
      candidate.account = @account if @account && candidate.account_id == @account.id
      raise Mastodon::Persistence::RecordInvalid, candidate unless candidate.valid?

      fields = UPDATABLE.reject { |name| candidate.public_send(name) == public_send(name) }
      return self if fields.empty?

      binds = fields.to_h do |name|
        value = candidate.public_send(name)
        value = REPLIES_POLICIES.fetch(value) if name == 'replies_policy'
        [name.to_sym, value]
      end
      row = nil
      ListQueries.db do |db|
        row = ListQueries::UpdateList.variant(*binds.keys).call(
          db, list_id: id, account_id:, now: Time.current.utc, **binds
        )
      end
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find List with 'id'=#{id.inspect}" unless row

      assign_from_row(row)
      self
    end

    def destroy!
      self.class.destroy_owned!(account_id, id)
    end

    def reload
      fresh = self.class.find_owned!(account_id, id)
      assign_from_row(fresh.attributes)
      self
    end

    def member_account_ids
      ListQueries.db { |db| ListQueries::MemberAccountIds.call(db, list_id: id) }
    end

    def active_member_ids
      ListQueries.db { |db| ListQueries::ActiveMemberIds.call(db, list_id: id) }
    end

    # Stock has_many :accounts (through list_accounts). A small view, not an AR
    # association: mutation validates exactly like ListAccount, reads are
    # Account records.
    def accounts
      @accounts ||= Accounts.new(self)
    end

    # Stock has_many :list_accounts. A small view for the delete check and
    # fixtures; production call sites use the explicit native queries.
    def list_accounts
      @list_accounts ||= Memberships.new(self)
    end

    def active_accounts
      Account.where(id: active_member_ids)
    end

    def show_list?
      replies_policy == 'list'
    end

    def show_followed?
      replies_policy == 'followed'
    end

    def show_none?
      replies_policy == 'none'
    end

    def assign_from_row(row)
      if row.is_a?(Hash)
        assign_attributes(row.symbolize_keys)
      else
        assign_attributes(self.class.attributes_from_row(row))
      end
      self
    end

    def attributes_from_database
      attributes.symbolize_keys
    end

    class Accounts
      include Enumerable

      def initialize(list)
        @list = list
      end

      def each(&block)
        relation.each(&block)
      end

      def to_a
        relation.to_a
      end

      alias to_ary to_a

      def size
        relation.size
      end

      def count
        size
      end

      def empty?
        relation.empty?
      end

      def select(*columns)
        relation.select(*columns)
      end

      def include?(account)
        return false if account.nil?

        ListQueries.db do |db|
          ListQueries::MembershipExists.call(db, list_id: @list.id, account_id: account.id).present?
        end
      end

      def <<(accounts)
        ApplicationRecord.transaction do
          Array(accounts).each do |account|
            Membership.create!(list: @list, account:)
          end
        end
        self
      end

      def relation
        Account.where(id: @list.member_account_ids)
      end
    end

    class Memberships
      include Enumerable

      def initialize(list)
        @list = list
      end

      def each(&block)
        to_a.each(&block)
      end

      def to_a
        Membership.for_list(@list.id)
      end

      alias to_ary to_a

      def size
        to_a.size
      end

      def empty?
        to_a.empty?
      end

      def first
        to_a.first
      end

      def sole
        to_a.sole
      end

      def create!(account:)
        Membership.create!(list: @list, account:)
      end

      def destroy_all
        ListQueries.db { |db| ListQueries::DeleteMembershipsForList.call(db, list_id: @list.id) }
      end
    end

    private

    def validate_account_presence
      return if @account
      return errors.add(:account, :required) unless account_id

      errors.add(:account, :required) unless Account.exists?(id: account_id)
    end

    def validate_account_lists_limit
      return unless account_id

      count = ListQueries.db { |db| ListQueries::OwnedCount.call(db, account_id:) }
      errors.add(:base, I18n.t('lists.errors.limit')) if count >= PER_ACCOUNT_LIMIT
    end

    def normalize_attributes(attributes)
      attributes.to_h.symbolize_keys
    end
  end
end
