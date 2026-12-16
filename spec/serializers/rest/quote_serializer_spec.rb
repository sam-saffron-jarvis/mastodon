# frozen_string_literal: true

require 'rails_helper'

RSpec.describe REST::QuoteSerializer do
  subject do
    serialized_record_json(
      quote,
      described_class,
      options: {
        scope: current_user,
        scope_name: :current_user,
        source_requested: source_requested,
      }
    )
  end

  let(:current_user) { Fabricate(:user) }
  let(:quote) { Fabricate(:quote) }
  let(:source_requested) { false }

  context 'with a pending quote' do
    it 'returns expected values' do
      expect(subject.deep_symbolize_keys)
        .to include(
          quoted_status: nil,
          state: 'pending'
        )
    end
  end

  context 'with an accepted quote' do
    let(:quote) { Fabricate(:quote, state: :accepted) }

    it 'returns expected values' do
      expect(subject.deep_symbolize_keys)
        .to include(
          quoted_status: be_a(Hash),
          state: 'accepted'
        )
    end
  end

  context 'with an accepted quote of a deleted post' do
    let(:quote) { Fabricate(:quote, state: :accepted) }

    before do
      quote.quoted_status.destroy!
      quote.reload
    end

    it 'returns expected values' do
      expect(subject.deep_symbolize_keys)
        .to include(
          quoted_status: nil,
          state: 'deleted'
        )
    end
  end

  context 'with an accepted quote of a blocked user' do
    let(:quote) { Fabricate(:quote, state: :accepted) }

    before do
      quote.quoted_account.block!(current_user.account)
    end

    it 'returns expected values' do
      expect(subject.deep_symbolize_keys)
        .to include(
          quoted_status: nil,
          state: 'unauthorized'
        )
    end
  end

  context 'when the viewer blocks and mutes the quoted author' do
    let(:quote) { Fabricate(:quote, state: :accepted) }

    it 'prioritizes the account block, but still includes the visible post' do
      current_user.account.block!(quote.quoted_account)
      current_user.account.mute!(quote.quoted_account)

      expect(subject).to include(
        'state' => 'blocked_account',
        'quoted_status' => include('id' => quote.quoted_status_id.to_s)
      )
    end
  end

  context 'with a blocked quoted domain' do
    let(:quoted_author) { Fabricate(:remote_account) }
    let(:quote) { Fabricate(:quote, quoted_status: Fabricate(:status, account: quoted_author), status: Fabricate(:status), state: :accepted) }

    it 'labels the domain block without hiding an otherwise visible post' do
      current_user.account.block_domain!(quoted_author.domain)
      current_user.account.block!(quoted_author)

      expect(subject).to include(
        'state' => 'blocked_domain',
        'quoted_status' => include('id' => quote.quoted_status_id.to_s)
      )
    end
  end

  context 'when the viewer mutes the quoted author' do
    let(:quote) { Fabricate(:quote, state: :accepted) }

    it 'labels the mute while keeping the visible post' do
      current_user.account.mute!(quote.quoted_account)

      expect(subject).to include(
        'state' => 'muted_account',
        'quoted_status' => include('id' => quote.quoted_status_id.to_s)
      )
    end
  end

  context 'when quoting a followers-only post' do
    let(:author) { Fabricate(:account) }
    let(:target) { Fabricate(:status, account: author, visibility: :private) }
    let(:quote) { Fabricate(:quote, status: Fabricate(:status, account: author), quoted_status: target, state: :accepted) }

    it 'does not include the target without a follow or mention' do
      expect(subject).to include('state' => 'unauthorized', 'quoted_status' => nil)
    end

    it 'includes the target when a silent mention grants access without exposing that mention' do
      Mention.new(account: current_user.account, status: target, silent: true).save!

      expect(subject).to include(
        'state' => 'accepted',
        'quoted_status' => include('id' => target.id.to_s, 'mentions' => [])
      )
    end
  end

  context 'when rendering the source of a pending quote' do
    let(:source_requested) { true }

    it 'includes the source of a visible pending quote' do
      expect(subject).to include(
        'state' => 'pending',
        'quoted_status' => include('id' => quote.quoted_status_id.to_s)
      )
    end

    it 'does not show the quoted post to an unauthorized viewer' do
      quote.quoted_account.block!(current_user.account)

      expect(subject).to include('state' => 'pending', 'quoted_status' => nil)
    end
  end

  context 'with a recursive accepted quote' do
    let(:status) { Fabricate(:status) }
    let(:quote) { Fabricate(:quote, status: status, quoted_status: status, state: :accepted) }

    it 'returns expected values' do
      expect(subject.deep_symbolize_keys)
        .to include(
          quoted_status: be_a(Hash),
          state: 'accepted'
        )
    end
  end
end
