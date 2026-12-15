# frozen_string_literal: true

# == Schema Information
#
# Table name: instances
#
#  accounts_count :bigint(8)
#  domain         :string           primary key
#

# Replacement for the retired Instance ActiveRecord model (a read-only
# materialized view). Reads and refreshes use InstanceQueries; domain-related
# rows are resolved through the retired models' explicit lookups.
class Instance
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new

  attribute :domain, S
  attribute :accounts_count, I

  attr_accessor :failure_days
  attr_writer :domain_block, :unavailable_domain, :domain_allow

  class << self
    def table_name = 'instances'
    def primary_key = 'domain'
    def column_names = %w(domain accounts_count)

    def default_per_page
      @per_page || (defined?(Kaminari) ? Kaminari.config.default_per_page : 40)
    end

    def paginates_per(count)
      @per_page = count.to_i
    end

    def refresh
      populated = read { |db| InstanceQueries::Populated.call(db) }&.populated
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        if populated
          InstanceQueries::RefreshConcurrently.call(db)
        else
          InstanceQueries::Refresh.call(db)
        end
      end
    end

    def lookup(domain)
      return if domain.nil?

      row = read { |db| InstanceQueries::FindByDomain.call(db, domain: domain.to_s) }
      from_row(row) if row
    end

    def find(id)
      domain = id.respond_to?(:domain) ? id.domain : id
      lookup(domain) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Instance with 'id'=#{id.inspect}")
    end

    def for_moderation(domain)
      lookup(domain) || new(domain:)
    end

    def known_domain?(domain)
      return false if domain.nil?

      read { |db| !InstanceQueries::ExistsByDomain.call(db, domain: domain.to_s).nil? }
    end

    def count
      read { |db| InstanceQueries::Count.call(db) }
    end

    def domains
      read { |db| InstanceQueries::Domains.call(db) }
    end

    def public_peer_domains
      read { |db| InstanceQueries::PublicPeerDomains.call(db) }
    end

    def search_peer_domains(prefix, limit:)
      escaped = prefix.to_s.gsub(/[\\%_]/) { |char| "\\#{char}" }
      pattern = "#{escaped}%"
      read { |db| InstanceQueries::PeerPrefix.call(db, pattern:, limit:) }
    end

    def domain_family(domain)
      subdomain_pattern = "%.#{domain}"
      read { |db| InstanceQueries::DomainFamily.call(db, subdomain_pattern:) }
    end

    def domains_with_follows(domains)
      return [] if domains.empty?

      read { |db| InstanceQueries::DomainsWithFollows.call(db, domains: Array(domains).map(&:to_s)) }
    end

    def each_searchable_batch(batch_size: 1_000)
      return enum_for(__method__, batch_size:) unless block_given?

      after_domain = nil
      loop do
        rows = read do |db|
          query = InstanceQueries::SearchableBatch
          if after_domain
            query.variant(:after_domain).call(db, limit: batch_size, after_domain:)
          else
            query.call(db, limit: batch_size)
          end
        end
        break if rows.empty?

        yield rows.map { |row| from_row(row) }
        break if rows.size < batch_size

        after_domain = rows.last.domain
      end
    end

    def from_row(row)
      instantiate(domain: row.domain, accounts_count: row.accounts_count)
    end
  end

  def id
    domain
  end

  def readonly?
    true
  end

  def domain_block
    return @domain_block if defined?(@domain_block)

    @domain_block = DomainBlock.exact_rule(domain)
  end

  def unavailable_domain
    return @unavailable_domain if defined?(@unavailable_domain)

    @unavailable_domain = UnavailableDomain.find_by(domain: domain)
  end

  def domain_allow
    return @domain_allow if defined?(@domain_allow)

    @domain_allow = NativeDomainAllow.find_by(domain: domain)
  end

  def delivery_failure_tracker
    @delivery_failure_tracker ||= DeliveryFailureTracker.new(domain)
  end

  def purgeable?
    unavailable? || domain_block&.suspend?
  end

  def unavailable?
    unavailable_domain.present?
  end

  def failing?
    failure_days.present? || unavailable?
  end

  def to_param
    domain
  end

  alias to_log_human_identifier to_param

  delegate :exhausted_deliveries_days, to: :delivery_failure_tracker

  def availability_over_days(num_days, end_date = Time.now.utc.to_date)
    failures_map    = exhausted_deliveries_days.index_with { true }
    period_end_at   = exhausted_deliveries_days.last || end_date
    period_start_at = period_end_at - num_days.days

    (period_start_at..period_end_at).map do |date|
      [date, failures_map[date]]
    end
  end
end
