# frozen_string_literal: true

class RelationshipFilter
  KEYS = %i(
    relationship
    status
    by_domain
    activity
    order
    location
  ).freeze

  def initialize(account, params)
    @account = account
    @params = params.to_h.symbolize_keys
  end

  def page(number, limit:)
    offset = ([number.to_i, 1].max - 1) * limit
    parts, binds = predicates
    page_parts = @params[:order].to_s.strip == 'active' ? parts + [:active] : parts
    total, rows = Account.read do |db|
      [RelationshipFilterQueries::Count.variant(*parts).call(db, **binds),
       RelationshipFilterQueries::Page.variant(*page_parts).call(db, **binds, limit:, offset:)]
    end
    accounts = rows.map { |row| Account.instantiate(row.account_attributes) }
    Kaminari.paginate_array(accounts, total_count: total, limit:, offset:)
  end

  private

  def predicates
    relationship = (@params[:relationship].presence || 'following').to_s.strip
    case relationship
    when 'following', 'followed_by', 'mutual'
      binds = { account_id: @account.id }
    when 'invited'
      binds = { inviter_id: @account.user&.id }
    else
      raise Mastodon::InvalidParameterError, "Unknown relationship: #{relationship}"
    end
    parts = [relationship.to_sym]
    @params.each do |key, raw|
      next if raw.blank? || %i(page relationship).include?(key)

      value = raw.to_s.strip
      case [key, value]
      in [:by_domain, String]
        parts << :domain
        binds[:domain] = value
      in [:location, 'local' | 'remote'] | [:status, 'moved' | 'primary']
        parts << value.to_sym
      in [:activity, 'dormant']
        parts << :dormant
        binds[:dormant_cutoff] = 1.month.ago
      in [:order, 'active' | 'recent']
        next
      else
        raise Mastodon::InvalidParameterError, "Unknown #{key}: #{value}"
      end
    end
    [parts, binds]
  end
end
