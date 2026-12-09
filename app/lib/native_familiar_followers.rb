# frozen_string_literal: true

module NativeFamiliarFollowers
  Queries = NativeFamiliarFollowerQueries

  module_function

  def load(ids, viewer_id)
    return [] if ids.empty?

    Qsql.with do |db|
      targets, follows = read_graph(db, ids, viewer_id)
      visible = targets.reject(&:hide_collections).to_set(&:id)
      follows = follows.select { |follow| visible.include?(follow.target_account_id) }
      followers = load_followers(db, follows.map(&:account_id).uniq)
      next :missing_follower if followers.nil?

      follows_by_target = follows.group_by(&:target_account_id)
      targets.map do |target|
        accounts = (follows_by_target[target.id] || []).map { |follow| followers.fetch(follow.account_id) }
        FamiliarFollowersPresenter::Result.new(id: target.id, accounts:)
      end
    end
  end

  def read_graph(db, ids, viewer_id)
    if ids.one?
      # With one target the follow membership test doesn't depend on its row.
      targets, follows = db.pipeline do |batch|
        [batch.call(Queries::Target, id: ids.first),
         batch.call(Queries::TargetFollows, id: ids.first, viewer_id:)]
      end
      return [targets.value, follows.value]
    end

    targets = Queries::Targets.call(db, ids:)
    follows = case targets.size
              when 0 then []
              when 1 then Queries::TargetFollows.call(db, id: targets.first.id, viewer_id:)
              else Queries::Follows.call(db, ids: targets.map(&:id), viewer_id:)
              end
    [targets, follows]
  end

  def load_followers(db, ids)
    return {} if ids.empty?

    rows = Queries::Followers.call(db, ids:)
    return unless rows.size == ids.size

    rows.transform_values do |row|
      Account.instantiate(row.account_attributes).tap do |account|
        stat = AccountStat.instantiate(row.stat_attributes) if row.stat_attributes
        account.association(:account_stat).target = stat
      end
    end
  end
end
