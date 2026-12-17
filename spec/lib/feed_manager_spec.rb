# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FeedManager do
  subject { described_class.instance }

  before do |example|
    unless example.metadata[:skip_stub]
      stub_const 'FeedManager::MAX_ITEMS', 10
      stub_const 'FeedManager::REBLOG_FALLOFF', 4
    end
  end

  it 'tracks at least as many statuses as reblogs', :skip_stub do
    expect(described_class::REBLOG_FALLOFF).to be <= described_class::MAX_ITEMS
  end

  describe '#key' do
    subject { described_class.instance.key(:home, 1) }

    it 'returns a string' do
      expect(subject).to be_a String
    end
  end

  describe '#filter?' do
    let(:alice) { Fabricate(:account, username: 'alice') }
    let(:bob)   { Fabricate(:account, username: 'bob', domain: 'example.com') }
    let(:jeff)  { Fabricate(:account, username: 'jeff') }
    let(:list) { Fabricate(:list, account: alice) }

    context 'with home feed' do
      it 'returns false for followee\'s status' do
        status = Fabricate(:status, text: 'Hello world', account: alice)
        bob.follow!(alice)
        expect(subject.filter?(:home, status, bob)).to be false
      end

      it 'returns false for reblog by followee' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reblog = Fabricate(:status, reblog: status, account: alice)
        bob.follow!(alice)
        expect(subject.filter?(:home, reblog, bob)).to be false
      end

      it 'returns true for post from account who blocked me' do
        status = Fabricate(:status, text: 'Hello, World', account: alice)
        alice.block!(bob)
        expect(subject.filter?(:home, status, bob)).to be true
      end

      it 'returns true for post from blocked account' do
        status = Fabricate(:status, text: 'Hello, World', account: alice)
        bob.block!(alice)
        expect(subject.filter?(:home, status, bob)).to be true
      end

      it 'returns true for reblog by followee of blocked account' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reblog = Fabricate(:status, reblog: status, account: alice)
        bob.follow!(alice)
        bob.block!(jeff)
        expect(subject.filter?(:home, reblog, bob)).to be true
      end

      it 'returns true for reblog by followee of muted account' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reblog = Fabricate(:status, reblog: status, account: alice)
        bob.follow!(alice)
        bob.mute!(jeff)
        expect(subject.filter?(:home, reblog, bob)).to be true
      end

      it 'returns true for reblog by followee of someone who is blocking recipient' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reblog = Fabricate(:status, reblog: status, account: alice)
        bob.follow!(alice)
        jeff.block!(bob)
        expect(subject.filter?(:home, reblog, bob)).to be true
      end

      it 'returns true for reblog from account with reblogs disabled' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reblog = Fabricate(:status, reblog: status, account: alice)
        bob.follow!(alice, reblogs: false)
        expect(subject.filter?(:home, reblog, bob)).to be true
      end

      it 'returns false for reply by followee to another followee' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: alice)
        bob.follow!(alice)
        bob.follow!(jeff)
        expect(subject.filter?(:home, reply, bob)).to be false
      end

      it 'returns false for reply by followee to recipient' do
        status = Fabricate(:status, text: 'Hello world', account: bob)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: alice)
        bob.follow!(alice)
        expect(subject.filter?(:home, reply, bob)).to be false
      end

      it 'returns false for reply by followee to self' do
        status = Fabricate(:status, text: 'Hello world', account: alice)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: alice)
        bob.follow!(alice)
        expect(subject.filter?(:home, reply, bob)).to be false
      end

      it 'returns true for reply by followee to non-followed account' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: alice)
        bob.follow!(alice)
        expect(subject.filter?(:home, reply, bob)).to be true
      end

      it 'returns true for the second reply by followee to a non-federated status' do
        reply        = Fabricate(:status, text: 'Reply 1', reply: true, account: alice)
        second_reply = Fabricate(:status, text: 'Reply 2', thread: reply, account: alice)
        bob.follow!(alice)
        expect(subject.filter?(:home, second_reply, bob)).to be true
      end

      it 'returns false for status by followee mentioning another account' do
        bob.follow!(alice)
        jeff.follow!(alice)
        status = PostStatusService.new.call(alice, text: 'Hey @jeff')
        expect(subject.filter?(:home, status, bob)).to be false
      end

      it 'returns true for status by followee mentioning blocked account' do
        bob.block!(jeff)
        bob.follow!(alice)
        status = PostStatusService.new.call(alice, text: 'Hey @jeff')
        expect(subject.filter?(:home, status, bob)).to be true
      end

      it 'returns true for reblog of a personally blocked domain' do
        alice.block_domain!('example.com')
        alice.follow!(jeff)
        status = Fabricate(:status, text: 'Hello world', account: bob)
        reblog = Fabricate(:status, reblog: status, account: jeff)
        expect(subject.filter?(:home, reblog, alice)).to be true
      end

      it 'returns true for German post when follow is set to English only' do
        alice.follow!(bob, languages: %w(en))
        status = Fabricate(:status, text: 'Hallo Welt', account: bob, language: 'de')
        expect(subject.filter?(:home, status, alice)).to be true
      end

      it 'returns false for German post when follow is set to German' do
        alice.follow!(bob, languages: %w(de))
        status = Fabricate(:status, text: 'Hallo Welt', account: bob, language: 'de')
        expect(subject.filter?(:home, status, alice)).to be false
      end

      # The native store reads the row, so exclusive must be persisted instead
      # of stubbing the retired List.where scope.
      it 'returns true for post from followee on exclusive list' do
        list.update!(exclusive: true)
        alice.follow!(bob)
        list.add_members!(bob)
        status = Fabricate(:status, text: 'I post a lot', account: bob)
        expect(subject.filter?(:home, status, alice)).to be true
        expect(subject.filter(:home, status, alice)).to be :skip_home
      end

      it 'returns true for reblog from followee on exclusive list' do
        list.update!(exclusive: true)
        alice.follow!(jeff)
        list.add_members!(jeff)
        status = Fabricate(:status, text: 'I post a lot', account: bob)
        reblog = Fabricate(:status, reblog: status, account: jeff)
        expect(subject.filter?(:home, reblog, alice)).to be true
        expect(subject.filter(:home, reblog, alice)).to be :skip_home
      end

      it 'returns false for post from followee on non-exclusive list' do
        list.exclusive = false
        alice.follow!(bob)
        list.add_members!(bob)
        status = Fabricate(:status, text: 'I post a lot', account: bob)
        expect(subject.filter?(:home, status, alice)).to be false
      end

      it 'returns false for reblog from followee on non-exclusive list' do
        list.exclusive = false
        alice.follow!(jeff)
        list.add_members!(jeff)
        status = Fabricate(:status, text: 'I post a lot', account: bob)
        reblog = Fabricate(:status, reblog: status, account: jeff)
        expect(subject.filter?(:home, reblog, alice)).to be false
      end
    end

    context 'with list feed' do
      let(:list) { Fabricate(:list, account: bob) }

      before do
        bob.follow!(alice)
        Lists::Membership.create!(list:, account: alice)
      end

      it "returns false for followee's status" do
        status = Fabricate(:status, text: 'Hello world', account: alice)

        expect(subject.filter?(:list, status, list)).to be false
      end

      it 'returns false for reblog by followee' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reblog = Fabricate(:status, reblog: status, account: alice)

        expect(subject.filter?(:list, reblog, list)).to be false
      end
    end

    context 'with mentions feed' do
      it 'returns true for status that mentions blocked account' do
        bob.block!(jeff)
        status = PostStatusService.new.call(alice, text: 'Hey @jeff')
        expect(subject.filter?(:mentions, status, bob)).to be true
      end

      it 'returns true for status that replies to a blocked account' do
        status = Fabricate(:status, text: 'Hello world', account: jeff)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: alice)
        bob.block!(jeff)
        expect(subject.filter?(:mentions, reply, bob)).to be true
      end

      it 'returns false for status by limited account who recipient is not following' do
        status = Fabricate(:status, text: 'Hello world', account: alice)
        alice.silence!
        expect(subject.filter?(:mentions, status, bob)).to be false
      end

      it 'returns false for status by followed limited account' do
        status = Fabricate(:status, text: 'Hello world', account: alice)
        alice.silence!
        bob.follow!(alice)
        expect(subject.filter?(:mentions, status, bob)).to be false
      end
    end
  end

  describe 'tag delivery' do
    it 'checks the author domain and active mentions without applying the follow language filter' do
      viewer = Fabricate(:account)
      remote = Fabricate(:remote_account)
      muted = Fabricate(:account)
      viewer.follow!(remote, languages: %w(en))
      viewer.mute!(muted)
      post = Fabricate(:status, account: remote, language: 'de')
      other = Fabricate(:status, account: remote)
      Fabricate(:mention, status: other, account: muted)
      expect(subject.filter(:tags, post, viewer)).to be_nil
      expect(subject.filter(:tags, other, viewer)).to eq(:filter)
      viewer.block_domain!(remote.domain)
      expect(subject.filter(:tags, post, viewer)).to eq(:filter)
    end
  end

  describe '#push_to_home' do
    let(:alice) { Fabricate(:account, username: 'alice') }

    it 'trims timelines if they will have more than FeedManager::MAX_ITEMS' do
      account = Fabricate(:account)
      status = Fabricate(:status)
      members = Array.new(described_class::MAX_ITEMS) { |count| [count, count] }
      redis.zadd("feed:home:#{account.id}", members)

      subject.push_to_home(account, status)

      expect(redis.zcard("feed:home:#{account.id}")).to eq described_class::MAX_ITEMS
    end

    it 'does not save a status to home when user has display_own_posts disabled' do
      user = Fabricate(:user)
      post = Fabricate(:status, account: user.account)
      user.settings['display_own_posts'] = false

      # post will be ignored
      expect(subject.push_to_home(user.account, post)).to be false
    end

    it 'does not save replies to home when user has display_own_posts disabled' do
      user = Fabricate(:user)
      user.settings['display_own_posts'] = false
      status = Fabricate(:status, text: 'Hello world', account: alice)
      reply  = Fabricate(:status, text: 'Nay', thread: status, account: user.account)

      # post will be ignored
      expect(subject.push_to_home(user.account, reply)).to be false
    end

    it 'does not save a status to home when user has display_own_boosts on standard setting (disabled)' do
      user = Fabricate(:user)
      status = Fabricate(:status, text: 'Hello world', account: alice)
      reblog = Fabricate(:status, reblog: status, account: user.account)

      # post will be ignored
      expect(subject.push_to_home(user.account, reblog)).to be false
    end

    it 'saves a status to home when user has display_own_boosts enabled' do
      user = Fabricate(:user)
      user.settings['display_own_boosts'] = true
      status = Fabricate(:status, text: 'Hello world', account: alice)
      reblog = Fabricate(:status, reblog: status, account: user.account)

      # post will be added
      expect(subject.push_to_home(user.account, reblog)).to be true
    end

    it 'saves replies on a boosted post to home when user has display_own_boosts disabled' do
      user = Fabricate(:user)
      user.settings['display_own_boosts'] = false
      status = Fabricate(:status, text: 'Hello world', account: alice)
      reblog = Fabricate(:status, reblog: status, account: user.account)
      reply  = Fabricate(:status, text: 'Nay', thread: reblog, account: user.account)

      # post will be added
      expect(subject.push_to_home(user.account, reply)).to be true
    end

    context 'with reblogs' do
      it 'saves reblogs of unseen statuses' do
        account = Fabricate(:account)
        reblogged = Fabricate(:status)
        reblog = Fabricate(:status, reblog: reblogged)

        expect(subject.push_to_home(account, reblog)).to be true
      end

      it 'does not save a new reblog of a recent status' do
        account = Fabricate(:account)
        reblogged = Fabricate(:status)
        reblog = Fabricate(:status, reblog: reblogged)

        subject.push_to_home(account, reblogged)

        expect(subject.push_to_home(account, reblog)).to be false
      end

      it 'saves a new reblog of an old status' do
        account = Fabricate(:account)
        reblogged = Fabricate(:status)
        reblog = Fabricate(:status, reblog: reblogged)

        subject.push_to_home(account, reblogged)

        # Fill the feed with intervening statuses
        described_class::REBLOG_FALLOFF.times do
          subject.push_to_home(account, Fabricate(:status))
        end

        expect(subject.push_to_home(account, reblog)).to be true
      end

      it 'does not save a new reblog of a recently-reblogged status' do
        account = Fabricate(:account)
        reblogged = Fabricate(:status)
        reblogs = Array.new(2) { Fabricate(:status, reblog: reblogged) }

        # The first reblog will be accepted
        subject.push_to_home(account, reblogs.first)

        # The second reblog should be ignored
        expect(subject.push_to_home(account, reblogs.last)).to be false
      end

      it 'saves a new reblog of a recently-reblogged status when previous reblog has been deleted' do
        account = Fabricate(:account)
        reblogged = Fabricate(:status)
        old_reblog = Fabricate(:status, reblog: reblogged)

        # The first reblog should be accepted
        expect(subject.push_to_home(account, old_reblog)).to be true

        # The first reblog should be successfully removed
        expect(subject.unpush_from_home(account, old_reblog)).to be true

        reblog = Fabricate(:status, reblog: reblogged)

        # The second reblog should be accepted
        expect(subject.push_to_home(account, reblog)).to be true
      end

      it 'does not save a new reblog of a multiply-reblogged-then-unreblogged status' do
        account   = Fabricate(:account)
        reblogged = Fabricate(:status)
        reblogs = Array.new(3) { Fabricate(:status, reblog: reblogged) }

        # Accept the reblogs
        subject.push_to_home(account, reblogs[0])
        subject.push_to_home(account, reblogs[1])

        # Unreblog the first one
        subject.unpush_from_home(account, reblogs[0])

        # The last reblog should still be ignored
        expect(subject.push_to_home(account, reblogs.last)).to be false
      end

      it 'saves a new reblog of a long-ago-reblogged status' do
        account = Fabricate(:account)
        reblogged = Fabricate(:status)
        reblogs = Array.new(2) { Fabricate(:status, reblog: reblogged) }

        # The first reblog will be accepted
        subject.push_to_home(account, reblogs.first)

        # Fill the feed with intervening statuses
        described_class::REBLOG_FALLOFF.times do
          subject.push_to_home(account, Fabricate(:status))
        end

        # The second reblog should also be accepted
        expect(subject.push_to_home(account, reblogs.last)).to be true
      end
    end

    it "does not push when the given status's reblog is already inserted" do
      account = Fabricate(:account)
      reblog = Fabricate(:status)
      status = Fabricate(:status, reblog: reblog)
      subject.push_to_home(account, status)

      expect(subject.push_to_home(account, reblog)).to be false
    end
  end

  describe '#push_to_list' do
    let(:list_owner) { Fabricate(:account, username: 'list_owner') }
    let(:alice) { Fabricate(:account, username: 'alice') }
    let(:bob)   { Fabricate(:account, username: 'bob') }
    let(:eve)   { Fabricate(:account, username: 'eve') }
    let(:list)  { Fabricate(:list, account: list_owner) }

    before do
      list_owner.follow!(alice)
      list_owner.follow!(bob)
      list_owner.follow!(eve)

      list.add_members!(alice)
      list.add_members!(bob)
    end

    it "does not push when the given status's reblog is already inserted" do
      reblog = Fabricate(:status)
      status = Fabricate(:status, reblog: reblog)
      subject.push_to_list(list, status)

      expect(subject.push_to_list(list, reblog)).to be false
    end

    context 'when replies policy is set to no replies' do
      before do
        list.replies_policy = :none
      end

      it 'pushes statuses that are not replies' do
        status = Fabricate(:status, text: 'Hello world', account: bob)
        expect(subject.push_to_list(list, status)).to be true
      end

      it 'pushes statuses that are replies to list owner' do
        status = Fabricate(:status, text: 'Hello world', account: list_owner)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: bob)
        expect(subject.push_to_list(list, reply)).to be true
      end

      it 'does not push replies to another member of the list' do
        status = Fabricate(:status, text: 'Hello world', account: alice)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: bob)
        expect(subject.push_to_list(list, reply)).to be false
      end
    end

    context 'when replies policy is set to list-only replies' do
      before do
        list.replies_policy = :list
      end

      it 'pushes statuses that are not replies' do
        status = Fabricate(:status, text: 'Hello world', account: bob)
        expect(subject.push_to_list(list, status)).to be true
      end

      it 'pushes statuses that are replies to list owner' do
        status = Fabricate(:status, text: 'Hello world', account: list_owner)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: bob)
        expect(subject.push_to_list(list, reply)).to be true
      end

      it 'pushes replies to another member of the list' do
        status = Fabricate(:status, text: 'Hello world', account: alice)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: bob)
        expect(subject.push_to_list(list, reply)).to be true
      end

      it 'does not push replies to someone not a member of the list' do
        status = Fabricate(:status, text: 'Hello world', account: eve)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: bob)
        expect(subject.push_to_list(list, reply)).to be false
      end
    end

    context 'when replies policy is set to any reply' do
      before do
        list.replies_policy = :followed
      end

      it 'pushes statuses that are not replies' do
        status = Fabricate(:status, text: 'Hello world', account: bob)
        expect(subject.push_to_list(list, status)).to be true
      end

      it 'pushes statuses that are replies to list owner' do
        status = Fabricate(:status, text: 'Hello world', account: list_owner)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: bob)
        expect(subject.push_to_list(list, reply)).to be true
      end

      it 'pushes replies to another member of the list' do
        status = Fabricate(:status, text: 'Hello world', account: alice)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: bob)
        expect(subject.push_to_list(list, reply)).to be true
      end

      it 'pushes replies to someone not a member of the list' do
        status = Fabricate(:status, text: 'Hello world', account: eve)
        reply  = Fabricate(:status, text: 'Nay', thread: status, account: bob)
        expect(subject.push_to_list(list, reply)).to be true
      end
    end
  end

  describe '#unmerge_from_own_home' do
    it 'removes statuses from own home feed' do
      account = Fabricate(:account, id: 0)
      post = Fabricate(:status, account: account)
      subject.push_to_home(account, post)
      account.user.settings['display_own_posts'] = false

      subject.unmerge_from_own_home(account, true, false)

      expect(redis.zscore('feed:home:0', post.id)).to be_nil
      expect(redis.zrange('feed:home:0', 0, -1)).to_not include(post.id.to_s)
    end

    it 'removes reblogs from own home feed' do
      account = Fabricate(:account, id: 0)
      reblog = Fabricate(:status)
      status = Fabricate(:status, reblog: reblog, account: account)
      subject.push_to_home(account, status)
      account.user.settings['display_own_posts'] = false

      subject.unmerge_from_own_home(account, true, true)

      expect(redis.zscore('feed:home:0', status.id)).to be_nil
      expect(redis.zrange('feed:home:0', 0, -1)).to_not include(status.id.to_s)
    end
  end

  describe '#merge_into_own_home' do
    it 'inserts own posts into home feed' do
      account = Fabricate(:account, id: 0)
      post = Fabricate(:status, account: account)
      account.user.settings['display_own_posts'] = true
      subject.unpush_from_home(account, post)

      subject.merge_into_own_home(account, false, false)

      expect(redis.zrange('feed:home:0', 0, -1)).to include(post.id.to_s)
    end

    it 'inserts own reblogs into home feed' do
      account = Fabricate(:account, id: 0)
      reblog = Fabricate(:status)
      status = Fabricate(:status, reblog: reblog, account: account)
      account.user.settings['display_own_boosts'] = true

      subject.merge_into_own_home(account, true, false)

      expect(redis.zrange('feed:home:0', 0, -1)).to include(status.id.to_s)
    end
  end

  describe 'home and list backfill', :skip_stub do
    let(:viewer) { Fabricate(:account) }
    let(:author) { Fabricate(:account) }
    let(:list) { Fabricate(:list, account: viewer, replies_policy: :list) }

    before do
      viewer.follow!(author, languages: %w(en))
      list.add_members!(author)
    end

    it 'uses the same policies for queued posts and a whole page, without restoring a model per post' do
      muted = Fabricate(:account)
      viewer.mute!(muted)
      remote = Fabricate(:remote_account)
      viewer.block_domain!(remote.domain)
      hidden = Fabricate(:status)
      Fabricate(:mention, status: hidden, account: muted)
      discarded = Fabricate(:status)
      missing = Fabricate(:status, account: author, reblog: discarded)
      StatusFixture.write_row(discarded, deleted_at: Time.current)
      denied = [Fabricate(:status, account: author, language: 'de'),
                Fabricate(:status, account: author, reblog: hidden),
                Fabricate(:status, account: author, reblog: Fabricate(:status, account: remote)),
                Fabricate(:status, account: author, thread: Fabricate(:status)), Status.find(missing.id)]
      allowed = [Fabricate(:status, account: author, visibility: :private, language: 'en'),
                 Fabricate(:status, account: author, visibility: :unlisted, language: 'en'),
                 Fabricate(:status, account: author, reblog: Fabricate(:status)),
                 Fabricate(:status, account: author, thread: Fabricate(:status, account: viewer))]
      Fabricate(:status, account: author, visibility: :direct)
      Fabricate(:mention, status: allowed.first, account: muted, silent: true)
      denied.each { |post| expect(subject.filter(:home, post, viewer)).to eq(:filter) }
      allowed.each { |post| expect(subject.filter(:home, post, viewer)).to be_nil }
      viewer.user.aggregates_reblogs?
      expect(Status).not_to receive(:instantiate)
      expect(Account).not_to receive(:instantiate)

      reads = capture_notifications('sql.qsql') { subject.merge_into_home(author, viewer) }
      subject.merge_into_list(author, list)

      expect(reads.size).to be <= 3
      expect(redis.zrange(subject.key(:home, viewer.id), 0, -1)).to match_array(allowed.map { |post| post.id.to_s })
      expect(redis.zrange(subject.key(:list, list.id), 0, -1)).to match_array(allowed.map { |post| post.id.to_s })
    end

    it 'honours list reply membership and keeps an exclusive author out of home when rebuilding' do
      other = Fabricate(:account)
      viewer.follow!(other)
      list.update!(exclusive: true)
      list.add_members!(other)
      reply = Fabricate(:status, account: author, thread: Fabricate(:status, account: other))
      outsider = Fabricate(:status, account: author, thread: Fabricate(:status))
      own = Fabricate(:status, account: viewer, visibility: :direct)

      viewer.user.aggregates_reblogs?
      expect(Account).not_to receive(:instantiate)
      expect(Status).not_to receive(:instantiate)
      stub_const('FeedMaintenance::BATCH_SIZE', 1)
      expect(FeedMaintenance.home_members(viewer.id).map(&:account_id)).to eq([other.id, author.id])
      subject.populate_home(viewer)
      subject.populate_list(list)

      expect(redis.zrange(subject.key(:home, viewer.id), 0, -1)).to eq([own.id.to_s])
      ids = redis.zrange(subject.key(:list, list.id), 0, -1)
      expect(ids).to include(reply.id.to_s)
      expect(ids).not_to include(outsider.id.to_s)
      expect(ids).not_to include(own.id.to_s)
    end
  end

  describe '#merge_into_home' do
    it "does not push source account's statuses whose reblogs are already inserted" do
      account = Fabricate(:account, id: 0)
      reblog = Fabricate(:status)
      status = Fabricate(:status, reblog: reblog)
      subject.push_to_home(account, status)

      subject.merge_into_home(account, reblog.account)

      expect(redis.zscore('feed:home:0', reblog.id)).to be_nil
    end
  end

  describe '#unpush_from_home' do
    let(:receiver) { Fabricate(:account) }

    it 'leaves a reblogged status if original was on feed' do
      reblogged = Fabricate(:status)
      status    = Fabricate(:status, reblog: reblogged)

      subject.push_to_home(receiver, reblogged)
      described_class::REBLOG_FALLOFF.times { subject.push_to_home(receiver, Fabricate(:status)) }
      subject.push_to_home(receiver, status)

      # The reblogging status should show up under normal conditions.
      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to include(status.id.to_s)

      subject.unpush_from_home(receiver, status)

      # Restore original status
      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to_not include(status.id.to_s)
      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to include(reblogged.id.to_s)
    end

    it 'removes a reblogged status if it was only reblogged once' do
      reblogged = Fabricate(:status)
      status    = Fabricate(:status, reblog: reblogged)

      subject.push_to_home(receiver, status)

      # The reblogging status should show up under normal conditions.
      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to eq [status.id.to_s]

      subject.unpush_from_home(receiver, status)

      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to be_empty
    end

    it 'leaves a multiply-reblogged status if another reblog was in feed' do
      reblogged = Fabricate(:status)
      reblogs   = Array.new(3) { Fabricate(:status, reblog: reblogged) }

      reblogs.each do |reblog|
        subject.push_to_home(receiver, reblog)
      end

      # The reblogging status should show up under normal conditions.
      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to eq [reblogs.first.id.to_s]

      reblogs[0...-1].each do |reblog|
        subject.unpush_from_home(receiver, reblog)
      end

      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to eq [reblogs.last.id.to_s]
    end

    it 'sends push updates' do
      status = Fabricate(:status)

      subject.push_to_home(receiver, status)

      allow(redis).to receive_messages(publish: nil)
      subject.unpush_from_home(receiver, status)

      deletion = { event: :delete, payload: status.id.to_s }.to_json
      expect(redis).to have_received(:publish).with("timeline:#{receiver.id}", deletion)
    end
  end

  describe '#unmerge_tag_from_home' do
    let(:receiver) { Fabricate(:account) }
    let(:tag) { Fabricate(:tag) }

    it 'removes every post whose last source was the tag, including older replies, but keeps another followed tag' do
      other = Fabricate(:tag)
      TagFollows.find_or_create!(account: receiver, tag: other)
      shared = Fabricate(:status)
      shared.add_tag(other)
      reply = Fabricate(:status, thread: Fabricate(:status))
      edited = Fabricate(:status, visibility: :unlisted)
      key = subject.key(:home, receiver.id)
      [shared, reply, edited, *Fabricate.times(11, :status)].each do |post|
        post.add_tag(tag)
        redis.zadd(key, post.id, post.id)
      end

      subject.unmerge_tag_from_home(tag, receiver)

      expect(redis.zrange(key, 0, -1)).to eq([shared.id.to_s])
    end

    it 'leaves a tagged status' do
      status = Fabricate(:status)
      status.add_tag(tag)
      subject.push_to_home(receiver, status)

      subject.unmerge_tag_from_home(tag, receiver)

      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to_not include(status.id.to_s)
    end

    it 'remains a tagged status written by receiver\'s followee' do
      followee = Fabricate(:account)
      receiver.follow!(followee)

      status = Fabricate(:status, account: followee)
      status.add_tag(tag)
      subject.push_to_home(receiver, status)

      subject.unmerge_tag_from_home(tag, receiver)

      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to include(status.id.to_s)
    end

    it 'remains a tagged status written by receiver' do
      status = Fabricate(:status, account: receiver)
      status.add_tag(tag)
      subject.push_to_home(receiver, status)

      subject.unmerge_tag_from_home(tag, receiver)

      expect(redis.zrange("feed:home:#{receiver.id}", 0, -1)).to include(status.id.to_s)
    end
  end

  describe '#clear_from_home' do
    let(:account) { Fabricate(:account) }
    let(:followed_account) { Fabricate(:account) }
    let(:target_account) { Fabricate(:account) }
    let(:status_from_followed_account_first) { Fabricate(:status, account: followed_account) }
    let(:status_from_target_account) { Fabricate(:status, account: target_account) }
    let(:status_from_followed_account_mentions_target_account) { Fabricate(:status, account: followed_account).tap { |post| Fabricate(:mention, account: target_account, status: post) } }
    let(:status_mentions_target_account) { Fabricate(:status).tap { |post| Fabricate(:mention, account: target_account, status: post) } }
    let(:status_from_followed_account_reblogs_status_mentions_target_account) { Fabricate(:status, account: followed_account, reblog: status_mentions_target_account) }
    let(:status_from_followed_account_reblogs_status_from_target_account) { Fabricate(:status, account: followed_account, reblog: status_from_target_account) }
    let(:status_from_followed_account_next) { Fabricate(:status, account: followed_account) }

    before do
      [
        status_from_followed_account_first,
        status_from_followed_account_mentions_target_account,
        status_from_followed_account_reblogs_status_mentions_target_account,
        status_from_followed_account_reblogs_status_from_target_account,
        status_from_followed_account_next,
      ].each do |status|
        redis.zadd("feed:home:#{account.id}", status.id, status.id)
      end
    end

    it 'uses one selection and no status instances to remove list entries and announce their exact IDs' do
      list = Fabricate(:list, account: account)
      key = subject.key(:list, list.id)
      silent = Fabricate(:status)
      Fabricate(:mention, account: target_account, status: silent, silent: true)
      discarded = Fabricate(:status, account: target_account)
      StatusFixture.write_row(discarded, deleted_at: Time.current)
      removed = [status_from_target_account, status_from_followed_account_mentions_target_account,
                 status_from_followed_account_reblogs_status_mentions_target_account,
                 status_from_followed_account_reblogs_status_from_target_account]
      kept = [silent, discarded, status_from_followed_account_first]
      (removed + kept).each { |post| redis.zadd(key, post.id, post.id) }
      list.account.user.aggregates_reblogs?
      allow(redis).to receive(:publish)
      expect(Status).not_to receive(:instantiate)

      reads = capture_notifications('sql.qsql') { subject.clear_from_list(list, target_account) }

      expect(reads.size).to eq(1)
      expect(redis.zrange(key, 0, -1)).to match_array(kept.map { |post| post.id.to_s })
      expect(redis).to have_received(:publish).exactly(removed.size).times
      removed.each do |post|
        expect(redis).to have_received(:publish).with("timeline:list:#{list.id}", { event: :delete, payload: post.id.to_s }.to_json)
      end
    end

    it 'correctly cleans the home timeline' do
      subject.clear_from_home(account, target_account)

      # Snowflake IDs within the same millisecond need not be monotonic.
      # Check the original feed order rather than fixture creation order.
      survivor_ids = [status_from_followed_account_first.id.to_s, status_from_followed_account_next.id.to_s]
      expect(redis.zrange("feed:home:#{account.id}", 0, -1)).to eq survivor_ids.sort_by(&:to_i)
    end
  end
end
