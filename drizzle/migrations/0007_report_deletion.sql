-- Reports are deleted only through these SECURITY DEFINER functions so callers
-- cannot bypass resident ownership, review state, or administrator location scope.
CREATE OR REPLACE FUNCTION public.resident_delete_report(_report uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE r public.reports%ROWTYPE;
BEGIN
  IF NOT public.has_role(auth.uid(),'resident') THEN
    RAISE EXCEPTION 'Resident access required';
  END IF;
  SELECT * INTO r FROM public.reports WHERE id=_report FOR UPDATE;
  IF NOT FOUND OR r.resident_id <> auth.uid() THEN
    RAISE EXCEPTION 'Report not found';
  END IF;
  IF r.status <> 'submitted' OR r.incident_id IS NOT NULL THEN
    RAISE EXCEPTION 'Only reports awaiting review can be deleted';
  END IF;
  PERFORM public.audit('report.delete','report',r.id,jsonb_build_object(
    'reference',r.reference,'resident_id',r.resident_id,'status',r.status,'deleted_by','resident'
  ));
  DELETE FROM public.reports WHERE id=r.id;
END
$$;

CREATE OR REPLACE FUNCTION public.admin_delete_report(_report uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE r public.reports%ROWTYPE;
BEGIN
  PERFORM public.require_admin();
  SELECT * INTO r FROM public.reports WHERE id=_report FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Report not found';
  END IF;
  PERFORM public.require_location(r.location_id);
  PERFORM public.audit('report.delete','report',r.id,jsonb_build_object(
    'reference',r.reference,'resident_id',r.resident_id,'status',r.status,
    'incident_id',r.incident_id,'deleted_by','admin'
  ));
  DELETE FROM public.reports WHERE id=r.id;
END
$$;

REVOKE EXECUTE ON FUNCTION public.resident_delete_report(uuid),public.admin_delete_report(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.resident_delete_report(uuid),public.admin_delete_report(uuid) TO authenticated;

-- Allow removal of the evidence object before its report row is deleted.
CREATE POLICY "report img delete own pending or scoped admin" ON storage.objects FOR DELETE TO authenticated
USING (
  bucket_id='report-images' AND (
    EXISTS (
      SELECT 1 FROM public.reports r
      WHERE r.image_path=storage.objects.name
        AND r.resident_id=auth.uid()
        AND r.status='submitted'
        AND r.incident_id IS NULL
    )
    OR EXISTS (
      SELECT 1 FROM public.reports r
      WHERE r.image_path=storage.objects.name
        AND public.can_manage_location(r.location_id)
    )
  )
);
