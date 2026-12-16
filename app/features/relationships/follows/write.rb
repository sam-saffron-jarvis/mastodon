# frozen_string_literal: true

module Relationships::Follows::Write
  def self.call(account, target_account, reblogs: nil, notify: nil, languages: nil, uri: nil, rate_limit: false, bypass_limit: false)
    follow = ::Follow.find_pair(account, target_account)
    unless follow
      follow = ::Follow.new(account:, target_account:, show_reblogs: reblogs.nil? || reblogs,
                            notify: notify.nil? ? false : notify, languages:, uri:, rate_limit:,
                            bypass_follow_limit: bypass_limit)
      if insert(follow)
        ::Follow.current_transaction.after_commit { yield follow } if block_given?
        return follow
      end

      # Only the pair constraint identifies a competing follow. Look up its
      # winner after the failed transaction/savepoint; never retry the INSERT.
      follow = ::Follow.find_pair(account, target_account) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Follow")
    end

    update_options!(follow, reblogs:, notify:, languages:)
  end

  def self.update_options!(follow, reblogs: nil, notify: nil, languages: nil)
    follow.show_reblogs = reblogs unless reblogs.nil?
    follow.notify = notify unless notify.nil?
    follow.languages = languages unless languages.nil?
    follow.save! if follow.changed?
    follow
  end

  def self.insert(follow)
    follow.save!(recover_pair_conflict: true)
  rescue ::Follow::PairConflict
    false
  end
  private_class_method :insert
end
