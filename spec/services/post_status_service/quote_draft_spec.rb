# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::Draft do
  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:draft) { Status.new(account:, text: '', visibility: :public) }

  it 'attaches an unsaved quote with the real author and target inverses without a database write', :aggregate_failures do
    draft
    target.account
    query_events = capture_notifications('sql.qsql') do
      quote = described_class.attach(draft, target)

      expect(draft.quote).to equal(quote)
      expect(quote).to be_new_record.and be_pending
      expect(quote.status).to equal(draft)
      expect(quote.account).to equal(account)
      expect(quote.quoted_status).to equal(target)
      expect(quote.quoted_account).to equal(target.account)
      expect(draft).to be_new_record
    end
    expect(query_events).to be_empty
    expect(draft).to be_valid # A quote can be posted without commentary.
  end

  it 'does not replace the account or associations on another draft' do
    existing_draft = Status.new(account:, text: 'Already composing')

    described_class.attach(draft, target)

    expect(existing_draft).to have_attributes(quote: nil, account:, text: 'Already composing')
  end

  it 'rejects direct quotes without an active mention of the quoted author', :aggregate_failures do
    draft.build_mention(account: target.account, silent: true)

    expect { described_class.check_direct_mention!(draft, target, :direct) }
      .to raise_error(Mastodon::Persistence::RecordInvalid) do |error|
        expect(error.record.errors[:base]).to include(I18n.t('statuses.errors.quoted_user_not_mentioned'))
      end
  end
end
