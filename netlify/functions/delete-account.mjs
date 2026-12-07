export const config = {
  path: "/api/delete-account",
  method: ["POST"],
};

const buckets = [
  "lockin-avatars",
  "lockin-session-evidence",
  "lockin-shared-evidence",
];

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

async function readOwnedPaths(baseUrl, serviceKey, bucket, prefix, depth = 0) {
  if (depth > 8) throw new Error("Storage folder nesting exceeded the supported limit.");
  const paths = [];
  const folders = [];
  let offset = 0;

  while (true) {
    const response = await fetch(`${baseUrl}/storage/v1/object/list/${encodeURIComponent(bucket)}`, {
      method: "POST",
      headers: {
        apikey: serviceKey,
        authorization: `Bearer ${serviceKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        prefix,
        limit: 1000,
        offset,
        sortBy: { column: "name", order: "asc" },
      }),
    });
    if (response.status === 404) return paths;
    if (!response.ok) throw new Error(`Could not list account files in ${bucket}.`);

    const entries = await response.json();
    for (const entry of entries) {
      const objectPath = `${prefix}/${entry.name}`;
      if (entry.id === null && entry.metadata === null) folders.push(objectPath);
      else paths.push(objectPath);
    }
    if (entries.length < 1000) break;
    offset += entries.length;
  }

  for (const folder of folders) {
    paths.push(...await readOwnedPaths(baseUrl, serviceKey, bucket, folder, depth + 1));
  }
  return paths;
}

async function removeObjects(baseUrl, serviceKey, bucket, paths) {
  for (let index = 0; index < paths.length; index += 1000) {
    const response = await fetch(`${baseUrl}/storage/v1/object/${encodeURIComponent(bucket)}`, {
      method: "DELETE",
      headers: {
        apikey: serviceKey,
        authorization: `Bearer ${serviceKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({ prefixes: paths.slice(index, index + 1000) }),
    });
    if (!response.ok) throw new Error(`Could not remove account files from ${bucket}.`);
  }
}

export default async (request) => {
  const baseUrl = (process.env.SUPABASE_URL || "").replace(/\/+$/, "");
  const anonKey = process.env.SUPABASE_ANON_KEY || process.env.SUPABASE_PUBLISHABLE_KEY || "";
  const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY || "";
  const authorization = request.headers.get("authorization") || "";
  const token = authorization.match(/^Bearer\s+(.+)$/i)?.[1];

  if (!baseUrl || !anonKey || !serviceKey) {
    return json({ error: "Account deletion is not configured on this site." }, 503);
  }
  if (!token) return json({ error: "Sign in again before deleting your account." }, 401);

  try {
    const identityResponse = await fetch(`${baseUrl}/auth/v1/user`, {
      headers: { apikey: anonKey, authorization: `Bearer ${token}` },
    });
    if (!identityResponse.ok) return json({ error: "Your session expired. Sign in again and retry." }, 401);
    const identity = await identityResponse.json();
    const userId = String(identity.id || "");
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(userId)) {
      return json({ error: "The signed-in account could not be verified." }, 401);
    }

    for (const bucket of buckets) {
      const paths = await readOwnedPaths(baseUrl, serviceKey, bucket, userId);
      await removeObjects(baseUrl, serviceKey, bucket, paths);
    }

    const deleteResponse = await fetch(`${baseUrl}/auth/v1/admin/users/${encodeURIComponent(userId)}`, {
      method: "DELETE",
      headers: { apikey: serviceKey, authorization: `Bearer ${serviceKey}` },
    });
    if (!deleteResponse.ok) throw new Error("Supabase could not delete the account.");

    return json({ deleted: true });
  } catch (error) {
    console.error("Account deletion failed:", error);
    return json({ error: error?.message || "Account deletion failed. Please retry." }, 500);
  }
};
