-- Private Storage bucket for chat image attachments. Path convention is
-- "<conversation_id>/<message_id>.jpg" so a single policy can scope access by
-- checking participancy in that conversation.
insert into storage.buckets (id, name, public)
values ('chat-photos', 'chat-photos', false)
on conflict (id) do nothing;

create policy "chat_photos_insert" on storage.objects for insert
    with check (
        bucket_id = 'chat-photos'
        and exists (
            select 1 from public.conversations c
            where c.id = ((storage.foldername(name))[1])::uuid
              and (c.member_a = auth.uid() or c.member_b = auth.uid())
        )
    );

create policy "chat_photos_select" on storage.objects for select
    using (
        bucket_id = 'chat-photos'
        and exists (
            select 1 from public.conversations c
            where c.id = ((storage.foldername(name))[1])::uuid
              and (c.member_a = auth.uid() or c.member_b = auth.uid())
        )
    );
