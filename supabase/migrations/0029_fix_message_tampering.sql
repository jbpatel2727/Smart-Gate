-- Found during the full-table audit. messages_update_status's comment said it
-- was meant to let a participant flip delivered_at/read_at only, but the
-- actual policy placed no column restriction — verified: the RECIPIENT of a
-- message could silently rewrite the SENDER's body text after the fact (chat
-- history tampering). No admin tier exists for this table, so a simple
-- trigger (not conditional on is_building_admin) is enough. Verified:
-- reproduced, fixed, reproduced again post-fix (rejected), confirmed the
-- legitimate read-receipt update still works.
create function public.enforce_message_update_scope()
returns trigger
language plpgsql
set search_path = public
as $$
begin
    if new.body is distinct from old.body
       or new.photo_path is distinct from old.photo_path
       or new.sender_id is distinct from old.sender_id
       or new.conversation_id is distinct from old.conversation_id
       or new.sent_at is distinct from old.sent_at
    then
        raise exception 'Only delivered_at/read_at may be updated on a message';
    end if;
    return new;
end;
$$;

create trigger trg_message_update_scope
    before update on public.messages
    for each row execute function public.enforce_message_update_scope();
