# frozen_string_literal: true

module Relationships::Follow::Write
  def self.call(account, target_account, reblogs: nil, notify: nil, languages: nil, uri: nil, rate_limit: false, bypass_limit: false)
    follow = ::Follow.find_pair(account, target_account) || create(account, target_account, show_reblogs: reblogs.nil? || reblogs, notify: notify.nil? ? false : notify, languages:, uri:, rate_limit:, bypass_follow_limit: bypass_limit)

    follow.show_reblogs = reblogs unless reblogs.nil?
    follow.notify = notify unless notify.nil?
    follow.languages = languages unless languages.nil?
    follow.save! if follow.changed?
    follow
  end

  def self.create(account, target_account, **options)
    follow = ::Follow.new(account:, target_account:, **options)
    follow.save!(recover_pair_conflict: true)
    follow
  rescue ::Follow::PairConflict
    # Only the pair constraint identifies a competing follow. Look up its
    # winner after the failed transaction/savepoint; never retry the INSERT.
    ::Follow.find_pair(account, target_account) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find Follow')
  end
  private_class_method :create
end
