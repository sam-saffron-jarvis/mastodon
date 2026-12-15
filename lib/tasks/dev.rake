# frozen_string_literal: true

namespace :dev do
  desc 'Populate database with test data. Can be run multiple times. Should not be run in production environments'
  task populate_sample_data: :environment do
    Chewy.strategy(:mastodon) do
      # Use normal model writes so reruns preserve the existing records and an
      # initial run still creates attachments, polls and other side effects.
      seed_record = ->(model, id, **attributes) { model.find_by(id:) || model.create!(id:, **attributes) }
      seed_attachment = lambda do |id, account, filename, **attributes|
        MediaAttachment.find_by(id:) || File.open(Rails.root.join('spec/fixtures/files', filename)) do |file|
          MediaAttachment.create!(id:, account:, file:, **attributes)
        end
      end
      seed_quote = ->(status, **attributes) { Quote.find_by(status_id: status.id) || Quote.create!(status:, **attributes) }

      # Create a valid account to showcase multiple post types
      showcase_account = seed_record.call(Account, 10_000_000, username: 'showcase_account')
      showcase_user = seed_record.call(
        User, 10_000_000,
        account_id: showcase_account.id,
        agreement: true,
        password: SecureRandom.hex,
        email: ENV.fetch('TEST_DATA_SHOWCASE_EMAIL', 'showcase_account@joinmastodon.org'),
        confirmed_at: Time.now.utc,
        approved: true,
        bypass_registration_checks: true
      )
      showcase_user.mark_email_as_confirmed!
      showcase_user.approve!
      showcase_account.reload

      french_post = seed_record.call(
        Status, 10_000_000,
        text: 'Ceci est un sondage public écrit en Français',
        language: 'fr',
        account: showcase_account,
        visibility: :public,
        poll_attributes: {
          voters_count: 0,
          account: showcase_account,
          expires_at: 1.day.from_now,
          options: ['ceci est un choix', 'ceci est un autre choix'],
          multiple: false,
        }
      )

      private_mentionless = seed_record.call(
        Status, 10_000_001,
        text: 'This is a private message written in English',
        language: 'en',
        account: showcase_account,
        visibility: :private
      )

      public_self_reply_with_cw = seed_record.call(
        Status, 10_000_002,
        text: 'This is a public self-reply written in English; it has a CW and a multi-choice poll',
        spoiler_text: 'poll (CW example)',
        language: 'en',
        account: showcase_account,
        visibility: :public,
        thread: french_post,
        poll_attributes: {
          voters_count: 0,
          account: showcase_account,
          expires_at: 1.day.from_now,
          options: ['this is a choice', 'this is another choice', 'you can chose any number of them'],
          multiple: true,
        }
      )
      ProcessHashtagsService.new.call(public_self_reply_with_cw)

      unlisted_self_reply_with_cw_tag_mention = seed_record.call(
        Status, 10_000_003,
        text: 'This is an unlisted (Quiet Public) self-reply written in #English; it has a CW, mentions @showcase_account, and uses an emoji 🦣',
        spoiler_text: 'CW example',
        language: 'en',
        account: showcase_account,
        visibility: :unlisted,
        thread: public_self_reply_with_cw
      )
      unless unlisted_self_reply_with_cw_tag_mention.mentions.any? { |mention| mention.account_id == showcase_account.id }
        Mention.create!(status: unlisted_self_reply_with_cw_tag_mention, account: showcase_account)
      end
      ProcessHashtagsService.new.call(unlisted_self_reply_with_cw_tag_mention)

      media_attachment = seed_attachment.call(10_000_000, showcase_account, '600x400.png', description: 'Mastodon logo')
      status_with_media = seed_record.call(
        Status, 10_000_004,
        text: "This is a public status with a picture and tags. The attached picture has an alt text\n\n#Mastodon #Logo #English #Test",
        ordered_media_attachment_ids: [media_attachment.id],
        account: showcase_account,
        visibility: :public
      )
      media_attachment.update(status_id: status_with_media.id)
      ProcessHashtagsService.new.call(status_with_media)

      media_attachment = seed_attachment.call(10_000_001, showcase_account, '600x400.png', description: 'Mastodon logo')
      status_with_sensitive_media = seed_record.call(
        Status, 10_000_005,
        text: "This is the same public status with a picture and tags, but it is marked as sensitive. The attached picture has an alt text\n\n#Mastodon #Logo #English #Test",
        ordered_media_attachment_ids: [media_attachment.id],
        account: showcase_account,
        visibility: :public,
        sensitive: true,
        thread: status_with_media
      )
      media_attachment.update(status_id: status_with_sensitive_media.id)
      ProcessHashtagsService.new.call(status_with_sensitive_media)

      media_attachment = seed_attachment.call(10_000_002, showcase_account, '600x400.png', description: 'Mastodon logo')
      status_with_cw_media = seed_record.call(
        Status, 10_000_006,
        text: "This is the same public status with a picture and tags, but it is behind a CW. The attached picture has an alt text\n\n#Mastodon #Logo #English #Test",
        spoiler_text: 'Mastodon logo',
        ordered_media_attachment_ids: [media_attachment.id],
        account: showcase_account,
        visibility: :public,
        sensitive: true,
        thread: status_with_sensitive_media
      )
      media_attachment.update(status_id: status_with_cw_media.id)
      ProcessHashtagsService.new.call(status_with_cw_media)

      media_attachment = seed_attachment.call(10_000_003, showcase_account, 'boop.ogg', description: 'Mastodon boop')
      status_with_audio = seed_record.call(
        Status, 10_000_007,
        text: "This is the same public status with an audio file and tags. The attached picture has an alt text\n\n#Mastodon #English #Test",
        ordered_media_attachment_ids: [media_attachment.id],
        account: showcase_account,
        visibility: :public,
        thread: status_with_cw_media
      )
      media_attachment.update(status_id: status_with_audio.id)
      ProcessHashtagsService.new.call(status_with_audio)

      media_attachment = seed_attachment.call(10_000_004, showcase_account, 'boop.ogg', description: 'Mastodon boop')
      status_with_sensitive_audio = seed_record.call(
        Status, 10_000_008,
        text: "This is the same public status with an audio file and tags, but it is marked as sensitive. The attached picture has an alt text\n\n#Mastodon #English #Test",
        ordered_media_attachment_ids: [media_attachment.id],
        account: showcase_account,
        visibility: :public,
        sensitive: true,
        thread: status_with_audio
      )
      media_attachment.update(status_id: status_with_sensitive_audio.id)
      ProcessHashtagsService.new.call(status_with_sensitive_audio)

      media_attachment = seed_attachment.call(10_000_005, showcase_account, 'boop.ogg', description: 'Mastodon boop')
      status_with_cw_audio = seed_record.call(
        Status, 10_000_009,
        text: "This is the same public status with an audio file and tags, but it is behind a CW. The attached picture has an alt text\n\n#Mastodon #English #Test",
        spoiler_text: 'Mastodon boop',
        ordered_media_attachment_ids: [media_attachment.id],
        account: showcase_account,
        visibility: :public,
        sensitive: true,
        thread: status_with_sensitive_audio
      )
      media_attachment.update(status_id: status_with_cw_audio.id)
      ProcessHashtagsService.new.call(status_with_cw_audio)

      media_attachments = [
        seed_attachment.call(10_000_006, showcase_account, '600x400.png', description: 'Mastodon logo'),
        seed_attachment.call(10_000_007, showcase_account, 'attachment.jpg'),
        seed_attachment.call(10_000_008, showcase_account, 'avatar-high.gif', description: 'Walking cartoon cat'),
        seed_attachment.call(10_000_009, showcase_account, 'text.png', description: 'Text saying “Hello Mastodon”'),
      ]
      status_with_multiple_attachments = seed_record.call(
        Status, 10_000_010,
        text: "This is a post with multiple attachments, not all of which have a description\n\n#Mastodon #English #Test",
        spoiler_text: 'multiple attachments',
        ordered_media_attachment_ids: media_attachments.pluck(:id),
        account: showcase_account,
        visibility: :public,
        sensitive: true,
        thread: status_with_cw_audio
      )
      media_attachments.each { |attachment| attachment.update!(status_id: status_with_multiple_attachments.id) }
      ProcessHashtagsService.new.call(status_with_multiple_attachments)

      remote_account = seed_record.call(
        Account, 10_000_001,
        username: 'fake.example',
        domain: 'example.org',
        uri: 'https://example.org/foo/bar',
        url: 'https://example.org/foo/bar',
        inbox_url: 'https://example.org/users/fake.example/inbox',
        locked: true
      )

      remote_formatted_post = seed_record.call(
        Status, 10_000_011,
        text: <<~HTML,
          <p>This is a post with a variety of HTML in it</p>
          <p>For instance, <strong>this text is bold</strong> and <b>this one as well</b>, while <del>this text is stricken through</del> and <s>this one as well</s>.</p>
          <blockquote>
            <p>This thing, here, is a block quote<br/>with some <strong>bold</strong> as well</p>
            <ul>
              <li>a list item</li>
              <li>
                and another with
                <ul>
                  <li>nested</li>
                  <li>items!</li>
                </ul>
              </li>
            </ul>
          </blockquote>
          <pre><code>// And this is some code
          // with two lines of comments
          </code></pre>
          <p>And this is <code>inline</code> code</p>
          <p>Finally, please observe this Ruby element: <ruby> 明日 <rp>(</rp><rt>Ashita</rt><rp>)</rp> </ruby></p>
        HTML
        account: remote_account,
        uri: 'https://example.org/foo/bar/baz',
        url: 'https://example.org/foo/bar/baz'
      )
      seed_record.call(Status, 10_000_012, account: showcase_account, reblog: remote_formatted_post)

      unattached_quote_post = seed_record.call(
        Status, 10_000_013,
        text: 'This is a quote of a post that does not exist',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        unattached_quote_post,
        quoted_status: nil
      )

      self_quote = seed_record.call(
        Status, 10_000_014,
        text: 'This is a quote of a public self-post',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        self_quote,
        quoted_status: status_with_media,
        state: :accepted
      )

      nested_self_quote = seed_record.call(
        Status, 10_000_015,
        text: 'This is a quote of a public self-post which itself is a self-quote',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        nested_self_quote,
        quoted_status: self_quote,
        state: :accepted
      )

      recursive_self_quote = seed_record.call(
        Status, 10_000_016,
        text: 'This is a recursive self-quote; no real reason for it to exist, but just to make sure we handle them gracefuly',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        recursive_self_quote,
        quoted_status: recursive_self_quote,
        state: :accepted
      )

      self_private_quote = seed_record.call(
        Status, 10_000_017,
        text: 'This is a public post of a private self-post: the quoted post should not be visible to non-followers',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        self_private_quote,
        quoted_status: private_mentionless,
        state: :accepted
      )

      uncwed_quote_cwed = seed_record.call(
        Status, 10_000_018,
        text: 'This is a quote without CW of a quoted post that has a CW',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        uncwed_quote_cwed,
        quoted_status: public_self_reply_with_cw,
        state: :accepted
      )

      cwed_quote_cwed = seed_record.call(
        Status, 10_000_019,
        text: 'This is a quote with a CW of a quoted post that itself has a CW',
        spoiler_text: 'Quote post with a CW',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        cwed_quote_cwed,
        quoted_status: public_self_reply_with_cw,
        state: :accepted
      )

      pending_quote_post = seed_record.call(
        Status, 10_000_020,
        text: 'This quote post is pending',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        pending_quote_post,
        quoted_status: remote_formatted_post,
        activity_uri: 'https://foo/bar',
        state: :pending
      )

      rejected_quote_post = seed_record.call(
        Status, 10_000_021,
        text: 'This quote post is rejected',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        rejected_quote_post,
        quoted_status: remote_formatted_post,
        activity_uri: 'https://foo/foo',
        state: :rejected
      )

      revoked_quote_post = seed_record.call(
        Status, 10_000_022,
        text: 'This quote post is revoked',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        revoked_quote_post,
        quoted_status: remote_formatted_post,
        activity_uri: 'https://foo/baz',
        state: :revoked
      )

      [public_self_reply_with_cw, private_mentionless].each do |status|
        StatusPin.create!(account: showcase_account, status:) unless StatusPin.for_pair(account_id: showcase_account.id, status_id: status.id)
      end

      showcase_account.update!(
        display_name: 'Mastodon test/showcase account',
        note: 'Test account to showcase many Mastodon features. Most of its posts are public, but some are private!'
      )

      remote_quote = seed_record.call(
        Status, 10_000_023,
        text: <<~HTML,
          <p>This is a self-quote of a remote formatted post</p>
          <p class="quote-inline">RE: <a href="https://example.org/foo/bar/baz">https://example.org/foo/bar/baz</a></p>
        HTML
        account: remote_account,
        uri: 'https://example.org/foo/bar/quote',
        url: 'https://example.org/foo/bar/quote'
      )
      seed_quote.call(
        remote_quote,
        quoted_status: remote_formatted_post,
        state: :accepted
      )
      seed_record.call(
        Status, 10_000_024,
        account: showcase_account,
        reblog: remote_quote
      )

      media_attachment = seed_attachment.call(10_000_010, showcase_account, 'attachment.jpg')
      quote_post_with_media = seed_record.call(
        Status, 10_000_025,
        text: "This is a status with a picture and tags which also quotes a status with a picture.\n\n#Mastodon #Test",
        ordered_media_attachment_ids: [media_attachment.id],
        account: showcase_account,
        visibility: :public
      )
      media_attachment.update(status_id: quote_post_with_media.id)
      ProcessHashtagsService.new.call(quote_post_with_media)
      seed_quote.call(
        quote_post_with_media,
        quoted_status: status_with_media,
        state: :accepted
      )

      showcase_sidekick_account = seed_record.call(Account, 10_000_002, username: 'showcase_sidekick')
      sidekick_user = seed_record.call(
        User, 10_000_001,
        account_id: showcase_sidekick_account.id,
        agreement: true,
        password: SecureRandom.hex,
        email: ENV.fetch('TEST_DATA_SHOWCASE_SIDEKICK_EMAIL', 'showcase_sidekick@joinmastodon.org'),
        confirmed_at: Time.now.utc,
        approved: true,
        bypass_registration_checks: true
      )
      sidekick_user.mark_email_as_confirmed!
      sidekick_user.approve!

      sidekick_post = seed_record.call(
        Status, 10_000_026,
        text: 'This post only exists to be quoted.',
        account: showcase_sidekick_account,
        visibility: :public
      )
      sidekick_quote_post = seed_record.call(
        Status, 10_000_027,
        text: 'This is a quote of a different user.',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        sidekick_quote_post,
        quoted_status: sidekick_post,
        activity_uri: 'https://foo/cross-account-quote',
        state: :accepted
      )

      quoted = seed_record.call(
        Status, 10_000_028,
        text: 'This should have a preview card: https://joinmastodon.org',
        account: showcase_account,
        visibility: :public
      )
      LinkCrawlWorker.perform_async(10_000_028)
      quoting = seed_record.call(
        Status, 10_000_029,
        text: 'This should quote a post with a preview card',
        account: showcase_account,
        visibility: :public
      )
      seed_quote.call(
        quoting,
        quoted_status: quoted,
        state: :accepted
      )

      seed_record.call(
        Status, 10_000_030,
        text: 'This post has a manual quote policy',
        account: remote_account,
        visibility: :public,
        quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public]
      )

      showcase_collection = seed_record.call(
        Collection, 10_000_031,
        account: showcase_account,
        name: 'Showcase Collection',
        description: 'super cool description',
        local: true,
        sensitive: false,
        discoverable: true
      )

      another_collection = seed_record.call(
        Collection, 10_000_032,
        account: showcase_account,
        name: 'Another Collection',
        description: 'super cool description',
        local: true,
        sensitive: false,
        discoverable: true
      )

      author = showcase_sidekick_account
      existing_reports = Report.filed_by_account(author.id).select { |item| item.target_account_id == showcase_account.id }
      report = existing_reports.find { |item| item.comment == 'not very nice' } ||
               Report.create!(account: author, target_account: showcase_account, comment: 'not very nice')

      CollectionReport.attach!(collection_id: showcase_collection.id, report_id: report.id)

      CollectionReport.attach!(collection_id: another_collection.id, report_id: report.id)

      unless existing_reports.any? { |item| item.comment == 'very unique comment' }
        Report.create!(account: author, target_account: showcase_account, comment: 'very unique comment', status_ids: [quoted.id, sidekick_quote_post.id])
      end
    end
  end
end
