# frozen_string_literal: true

module AccountMaintenance
  module_function

  def active_local_count
    Account.read { |db| Queries::ActiveLocalCount.call(db) }
  end

  def active_local_batches
    batches(Queries::ActiveLocal)
  end

  def remote_count(domain: nil)
    Account.read do |db|
      domain ? Queries::RemoteCount.variant(:domain).call(db, domain:) : Queries::RemoteCount.call(db)
    end
  end

  def remote_batches(domain: nil)
    domain ? batches(Queries::Remote, [:domain], domain:) : batches(Queries::Remote)
  end

  def domain_batches(domain)
    domains = Instance.by_domain_and_subdomains(domain).pluck(:domain)
    batches(Queries::OnDomains, [], domains:)
  end

  def prunable_count
    Account.read { |db| Queries::PrunableCount.call(db) }
  end

  def prunable_batches
    batches(Queries::Prunable)
  end

  def searchable_batches(limit: 1_000, except_id: nil)
    except_id ? batches(Queries::Searchable, [:except], limit:, except_id:) : batches(Queries::Searchable, [], limit:)
  end

  def cull_ids(domains)
    Account.read do |db|
      domains.empty? ? Queries::CullIds.call(db) : Queries::CullIds.variant(:domains).call(db, domains:)
    end
  end

  def cull_batches(ordered_ids, domains)
    ordered_ids.each_slice(1_000).lazy.map do |ids|
      rows = Account.read do |db|
        domains.empty? ? Queries::CullRows.call(db, ids:) : Queries::CullRows.variant(:domains).call(db, ids:, domains:)
      end
      by_id = rows.index_by(&:id)
      ids.filter_map { |id| Account.instantiate(by_id[id]&.account_attributes) }
    end
  end

  def batches(query, parts = [], limit: 1_000, **binds)
    Enumerator.new do |out|
      cursor = nil
      loop do
        rows = Account.read do |db|
          if cursor
            query.variant(*parts, :after).call(db, **binds, limit:, after_id: cursor)
          else
            query.variant(*parts).call(db, **binds, limit:)
          end
        end
        break if rows.empty?

        cursor = rows.last.id
        out << rows.map { |row| Account.instantiate(row.account_attributes) }
        break if rows.size < limit
      end
    end
  end
  private_class_method :batches
end
