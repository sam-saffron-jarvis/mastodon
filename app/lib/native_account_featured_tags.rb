# frozen_string_literal: true

module NativeAccountFeaturedTags
  PATH = %r{\A/api/v1/accounts/([1-9][0-9]{0,18})/featured_tags\z}
  ROUTE_KEYS = %i(account_id).freeze
  MAX_ACCOUNT_ID = (2**63) - 1
  private_constant :PATH, :ROUTE_KEYS, :MAX_ACCOUNT_ID

  TagView = Data.define(:name, :stored_display_name) do
    alias to_param name

    def display_name = stored_display_name || name
  end
  private_constant :TagView

  module_function

  def direct_request?(request)
    path = request.path_info
    return false unless request.get? && path.start_with?('/api/v1/accounts/') && path.end_with?('/featured_tags')

    return false unless path.ascii_only? && PATH.match?(path)
    return false unless NativeApiAuth.canonical_empty_get?(request, path, route_keys: ROUTE_KEYS)

    !request.respond_to?(:path_parameters) || request.path_parameters[:account_id] == path[PATH, 1]
  end

  def direct_connection?
    # FeaturedTags.for_account uses the Base-owned source and Tag attributes.
    HomeTimelineDatabase.status_creation_reader_available?(Account) && NativeApiAuth.account_show_connection? &&
      ActiveRecord::Base.connection_pool.equal?(Account.connection_pool) && Tag.connection_pool.equal?(Account.connection_pool) &&
      [Account, Tag].none? { |model| model.current_scope || model.global_current_scope || model.default_scopes? }
  end

  def load(account_id)
    # Rails finds no row for an integer outside the primary key’s bigint range.
    raise Mastodon::Persistence::RecordNotFound if account_id > MAX_ACCOUNT_ID

    result = HomeTimelineDatabase.read_status_creation(Account) do |db|
      row = NativeFeaturedTagQueries::ApiAccount.call(db, account_id:)
      raise Mastodon::Persistence::RecordNotFound unless row

      owner = NativeTimeline::Accounts::Account.new(row)
      return [] if owner.unavailable?

      # Same statement as FeaturedTags.for_account: array order is intentionally
      # unspecified. Do not add a sort or change the join or projection.
      [owner, NativeFeaturedTagQueries::ForAccount.call(db, account_id:)]
    end

    return unless result

    account, rows = result
    rows.map do |row|
      attributes = row.tag_attributes
      tag = TagView.new(attributes['name'], attributes['display_name']) if attributes
      FeaturedTag.new(row.attributes, account:, tag:)
    end
  end
end
