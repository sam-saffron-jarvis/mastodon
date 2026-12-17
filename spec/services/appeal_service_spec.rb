# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AppealService, :inline_jobs do
  describe '#call' do
    let!(:admin) { Fabricate(:admin_user) }

    context 'with an existing strike' do
      let(:strike) { Fabricate(:account_warning) }
      let(:text) { 'Appeal text' }

      it 'creates an appeal and notifies staff' do
        emails = capture_emails { subject.call(strike, text) }

        expect(Appeal.last)
          .to have_attributes(
            strike: strike,
            text: text,
            account: strike.target_account
          )

        expect(emails.size)
          .to eq(1)

        expect(emails.first)
          .to have_attributes(
            to: contain_exactly(admin.email),
            subject: eq(
              I18n.t(
                'admin_mailer.new_appeal.subject',
                username: strike.target_account.acct,
                instance: Rails.configuration.x.local_domain
              )
            )
          )
      end
    end
  end

  it 'rejects a submission after the strike appeal window without persisting an appeal' do
    strike = Fabricate(:account_warning, created_at: (AccountWarning::APPEAL_WINDOW + 1.day).ago)

    expect { subject.call(strike, 'Please reconsider') }.to raise_error(Mastodon::Persistence::RecordInvalid)
    expect(Appeal.for_strike(strike.id)).to be_nil
  end
end
