# frozen_string_literal: true

class AccountFilter
  KEYS = %i(
    origin
    status
    role_ids
    username
    by_domain
    display_name
    email
    ip
    invited_by
    order
  ).freeze

  def initialize(params)
    @params = params.to_h.symbolize_keys
  end

  def page(number, limit: Account.default_per_page)
    parts, binds = predicates
    offset = ([number.to_i, 1].max - 1) * limit
    total = Account.read { |db| AccountFilterQueries::Count.variant(*parts).call(db, **binds) }
    sort = @params[:order].to_s == 'active' ? :by_activity : :recent
    accounts = fetch(parts + [sort, :offset], **binds, limit:, offset:)
    Kaminari.paginate_array(accounts, total_count: total, limit:, offset:)
  end

  def cursor_page(limit:, max_id: nil, since_id: nil, min_id: nil)
    parts, binds = predicates
    if max_id.present?
      parts << :before
      binds[:max_id] = max_id.to_i
    end
    if min_id.present? || since_id.present?
      parts << :after
      binds[:after_id] = (min_id.presence || since_id).to_i
    end
    parts << (min_id.present? ? :ascending : :recent)
    accounts = fetch(parts, **binds, limit:)
    min_id.present? ? accounts.reverse : accounts
  end

  # Batch actions can change an account's membership in this very filter.
  # Advance by ID rather than skipping rows by incrementing an offset.
  def each_matching(batch_size: 500)
    return enum_for(__method__, batch_size:) unless block_given?

    before = nil
    loop do
      accounts = cursor_page(limit: batch_size, max_id: before)
      accounts.each { |account| yield account }
      break if accounts.size < batch_size

      before = accounts.last.id
    end
  end

  private

  def fetch(parts, **binds)
    rows = Account.read { |db| AccountFilterQueries::Page.variant(*parts).call(db, **binds) }
    rows.map { |row| Account.instantiate(row.account_attributes) }
  end

  def relevant_params
    filters = @params.dup
    # The last explicit domain predicate wins; a remote origin is redundant
    # when an exact remote domain is present.
    if filters[:by_domain].present? && filters[:origin].present?
      if filters[:origin] == 'remote' || (filters[:origin] == 'local' && filters.keys.index(:origin) < filters.keys.index(:by_domain))
        filters.delete(:origin)
      elsif filters[:origin] == 'local'
        filters.delete(:by_domain)
      end
    end
    filters
  end

  def predicates
    parts = []
    binds = {}
    relevant_params.each do |key, value|
      next if value.blank? || key == :page

      case key
      when :origin, :status, :order
        allowed = case key
                  when :origin then %w(local remote)
                  when :status then %w(active pending suspended disabled silenced sensitized)
                  when :order then %w(active recent)
                  end
        raise Mastodon::InvalidParameterError, "Unknown #{key}: #{value}" unless allowed.include?(value.to_s)

        parts << value.to_sym unless key == :order
      when :by_domain then binds[:domain] = value.to_s.strip
      when :username then binds[:username] = "#{value.to_s.strip.delete_prefix('@')}%"
      when :display_name, :email then binds[key] = "#{value.to_s.strip}%"
      when :ip
        if valid_ip?(value)
          binds[:ip] = value.to_s
        else
          parts << :invalid_ip
        end
      when :invited_by then binds[:invited_by] = value.to_i
      when :role_ids then binds[:role_ids] = Array(value).map(&:to_i)
      else
        raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
      end
    end
    [parts + binds.keys, binds]
  end

  def valid_ip?(value)
    IPAddr.new(value.to_s) && true
  rescue IPAddr::InvalidAddressError
    false
  end
end
